using System.Text;
using System.Text.Json;
using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

/// <summary>
/// Orchestrateur de synchronisation différentielle bidirectionnelle entre IndexedDB et Google Drive / ThermoKeto/.
/// </summary>
public sealed class GoogleDriveSyncService(
    IGoogleAuthService auth,
    IGoogleDriveClient drive,
    IRecipeRepository repository,
    RecipeStateService state)
{
    public const string RootFolderName = "ThermoKeto";
    public const string UserPhotosFolderName = "user-photos";
    public const string BaseRecipesFileName = "recipes-base.json";
    public const string ChangesFileName = "recipes-changes.json";
    public const string PhotoManifestFileName = "photos-manifest.json";

    private const string MetaBaseChecksum = "baseChecksum";
    private const string MetaPhotoManifestChecksum = "photoManifestChecksum";
    private const string MetaLastSyncUtc = "lastSyncUtc";

    private readonly SemaphoreSlim _syncLock = new(1, 1);

    public SyncStatus Status { get; private set; } = new(SyncState.Idle);
    public event Action? OnStatusChanged;

    public async Task<SyncStatus> SyncAsync(bool interactive = false, CancellationToken ct = default)
    {
        await _syncLock.WaitAsync(ct);
        try
        {
            await state.InitializeAsync();

            if (!auth.IsConfigured)
            {
                return SetStatus(new SyncStatus(SyncState.Idle, Message: "Google Drive non configuré."));
            }

            var token = await auth.GetAccessTokenAsync(interactive);
            if (string.IsNullOrWhiteSpace(token))
            {
                var nextState = state.Changes.HasPendingPush ? SyncState.NeedsReconnect : SyncState.Offline;
                return SetStatus(new SyncStatus(
                    nextState,
                    await LoadLastSyncUtcAsync(),
                    PendingChangesCount: CountPendingChanges(),
                    Message: "Connexion Google requise pour synchroniser."));
            }

            SetStatus(new SyncStatus(SyncState.Syncing, await LoadLastSyncUtcAsync(), CountPendingChanges(), "Synchronisation en cours…"));

            var rootFolderId = await drive.EnsureFolderAsync(token, RootFolderName, ct: ct);
            var rootFiles = await drive.ListFilesInFolderAsync(token, rootFolderId, ct);
            var byName = IndexLatestByName(rootFiles);

            // 1. Base de recettes Mac (téléchargée uniquement si checksum différent)
            if (byName.TryGetValue(BaseRecipesFileName, out var baseFile))
            {
                var localChecksum = await repository.LoadMetaAsync(MetaBaseChecksum);
                var remoteKey = baseFile.Md5Checksum ?? baseFile.ModifiedTime ?? string.Empty;
                if (!string.Equals(localChecksum, remoteKey, StringComparison.Ordinal) || state.BaseRecipes.Count == 0)
                {
                    var json = await drive.DownloadTextAsync(token, baseFile.Id, ct);
                    var parsed = RecipeJsonExchangeService.DeserializeRecipes(json);
                    if (parsed.Error is not null)
                    {
                        return SetStatus(new SyncStatus(
                            SyncState.Error,
                            await LoadLastSyncUtcAsync(),
                            CountPendingChanges(),
                            $"Fichier {BaseRecipesFileName} invalide sur Google Drive : {parsed.Error}"));
                    }

                    await state.ReplaceBaseRecipesAsync(parsed.Recipes);
                    await repository.SaveMetaAsync(MetaBaseChecksum, remoteKey);
                }
            }

            // 2. Manifeste photos Mac (téléchargé uniquement si checksum différent)
            if (byName.TryGetValue(PhotoManifestFileName, out var manifestFile))
            {
                var localManifestKey = await repository.LoadMetaAsync(MetaPhotoManifestChecksum);
                var remoteManifestKey = manifestFile.Md5Checksum ?? manifestFile.ModifiedTime ?? string.Empty;
                if (!string.Equals(localManifestKey, remoteManifestKey, StringComparison.Ordinal))
                {
                    var json = await drive.DownloadTextAsync(token, manifestFile.Id, ct);
                    var manifest = JsonSerializer.Deserialize<Dictionary<string, PhotoManifestEntry>>(
                        json,
                        RecipeJsonExchangeService.JsonOptions);
                    if (manifest is not null)
                    {
                        await state.UpdatePhotoManifestAsync(manifest);
                        await repository.SaveMetaAsync(MetaPhotoManifestChecksum, remoteManifestKey);
                    }
                }
            }

            // 3. Upload des photos utilisateur en attente AVANT la publication de recipes-changes.json
            var pendingPhotos = await repository.GetPendingPhotoUploadsAsync();
            if (pendingPhotos.Count > 0)
            {
                var userPhotosFolderId = await drive.EnsureFolderAsync(token, UserPhotosFolderName, rootFolderId, ct);
                var existingUserPhotos = IndexLatestByName(await drive.ListFilesInFolderAsync(token, userPhotosFolderId, ct));

                foreach (var photo in pendingPhotos)
                {
                    var fileName = state.Changes.UserPhotos.TryGetValue(photo.RecipeId, out var entry) && !string.IsNullOrWhiteSpace(entry.FileName)
                        ? entry.FileName
                        : $"{photo.RecipeId}.webp";

                    existingUserPhotos.TryGetValue(fileName, out var existing);
                    await drive.UploadFileAsync(
                        token,
                        userPhotosFolderId,
                        fileName,
                        photo.ContentType,
                        photo.Bytes,
                        existing?.Id,
                        ct);

                    await repository.MarkPhotoUploadedAsync(photo.CacheKey);
                }
            }

            // 4. Fusion déterministe de recipes-changes.json (recettes perso, éditions, suppressions, favoris, userPhotos, courses)
            RecipeChangeSet remoteChanges = new();
            byName.TryGetValue(ChangesFileName, out var changesFile);
            if (changesFile is not null)
            {
                var changesJson = await drive.DownloadTextAsync(token, changesFile.Id, ct);
                remoteChanges = JsonSerializer.Deserialize<RecipeChangeSet>(changesJson, RecipeJsonExchangeService.JsonOptions)
                    ?? new RecipeChangeSet();
            }

            var merge = SyncMerger.Merge(state.Changes, remoteChanges);
            var mustPush = state.Changes.HasPendingPush || merge.DiffersFromRemote || changesFile is null;

            if (mustPush)
            {
                var mergedJson = JsonSerializer.Serialize(merge.Merged, RecipeJsonExchangeService.JsonOptions);
                await drive.UploadFileAsync(
                    token,
                    rootFolderId,
                    ChangesFileName,
                    "application/json",
                    Encoding.UTF8.GetBytes(mergedJson),
                    changesFile?.Id,
                    ct);
            }

            // Re-fusionner avec state.Changes en cas d'édition concurrente pendant l'appel réseau
            var postUploadMerge = SyncMerger.Merge(state.Changes, merge.Merged);
            await state.ApplyMergedChangesAsync(postUploadMerge.Merged, hasPendingPush: postUploadMerge.DiffersFromRemote);

            var now = DateTimeOffset.UtcNow;
            await repository.SaveMetaAsync(MetaLastSyncUtc, now.ToString("O"));
            return SetStatus(new SyncStatus(
                SyncState.Synced,
                now,
                CountPendingChanges(),
                "Synchronisé avec Google Drive."));
        }
        catch (GoogleDriveUnauthorizedException)
        {
            await auth.InvalidateTokenAsync();
            return SetStatus(new SyncStatus(
                SyncState.NeedsReconnect,
                await LoadLastSyncUtcAsync(),
                CountPendingChanges(),
                "Session Google expirée — cliquez pour reconnecter (vos modifications locales sont préservées)."));
        }
        catch (HttpRequestException ex)
        {
            return SetStatus(new SyncStatus(
                SyncState.Offline,
                await LoadLastSyncUtcAsync(),
                CountPendingChanges(),
                $"Hors-ligne ou erreur réseau : {ex.Message}"));
        }
        catch (Exception ex)
        {
            return SetStatus(new SyncStatus(
                SyncState.Error,
                await LoadLastSyncUtcAsync(),
                CountPendingChanges(),
                $"Erreur de synchronisation : {ex.Message}"));
        }
        finally
        {
            _syncLock.Release();
        }
    }

    public async Task PushPendingChangesAsync(CancellationToken ct = default)
    {
        if (!auth.IsSignedIn || !state.Changes.HasPendingPush)
        {
            return;
        }

        await SyncAsync(interactive: false, ct);
    }

    private int CountPendingChanges() =>
        state.Changes.HasPendingPush ? 1 : 0;

    private async Task<DateTimeOffset?> LoadLastSyncUtcAsync()
    {
        var raw = await repository.LoadMetaAsync(MetaLastSyncUtc);
        return DateTimeOffset.TryParse(raw, out var dt) ? dt : null;
    }

    private SyncStatus SetStatus(SyncStatus status)
    {
        Status = status;
        OnStatusChanged?.Invoke();
        return status;
    }

    internal static Dictionary<string, DriveFileInfo> IndexLatestByName(IEnumerable<DriveFileInfo> files)
    {
        var dict = new Dictionary<string, DriveFileInfo>(StringComparer.Ordinal);
        foreach (var file in files)
        {
            if (!dict.TryGetValue(file.Name, out var existing))
            {
                dict[file.Name] = file;
                continue;
            }

            var fileTime = DateTimeOffset.TryParse(file.ModifiedTime, out var ft) ? ft : DateTimeOffset.MinValue;
            var existingTime = DateTimeOffset.TryParse(existing.ModifiedTime, out var et) ? et : DateTimeOffset.MinValue;
            if (fileTime >= existingTime)
            {
                dict[file.Name] = file;
            }
        }

        return dict;
    }
}
