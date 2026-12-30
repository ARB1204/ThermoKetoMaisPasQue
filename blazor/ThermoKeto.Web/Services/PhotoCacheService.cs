using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

public sealed record ResolvedPhoto(string Url, string Kind, int W, int H, bool IsUserPhoto);

public sealed record PhotoPrefetchProgress(int Completed, int Total, int Downloaded);

/// <summary>
/// Résolution et mise en cache paresseuse des photos (Priorité : Photo utilisateur PWA > Photo livre Mac > Illustration SVG).
/// </summary>
public sealed class PhotoCacheService(
    IRecipeRepository repository,
    RecipeStateService state,
    IGoogleAuthService auth,
    IGoogleDriveClient drive)
{
    private Dictionary<string, DriveFileInfo>? _bookDriveIndex;
    private Dictionary<string, DriveFileInfo>? _userDriveIndex;

    public HashSet<string> GetAllRecipeIdsWithPhoto()
    {
        var ids = new HashSet<string>(StringComparer.Ordinal);

        foreach (var (id, _) in state.PhotoManifest)
        {
            if (state.Changes.UserPhotos.TryGetValue(id, out var userPhoto) && userPhoto.IsDeleted)
            {
                continue;
            }

            ids.Add(id);
        }

        foreach (var (id, userPhoto) in state.Changes.UserPhotos)
        {
            if (!userPhoto.IsDeleted)
            {
                ids.Add(id);
            }
        }

        return ids;
    }

    public async Task<ResolvedPhoto?> GetDisplayPhotoAsync(string recipeId, CancellationToken ct = default)
    {
        // 1. Priorité absolue à la photo utilisateur (ou à son tombstone de suppression)
        if (state.Changes.UserPhotos.TryGetValue(recipeId, out var userPhoto))
        {
            if (userPhoto.IsDeleted)
            {
                return null;
            }

            var cacheKey = $"user:{recipeId}";
            var url = await GetOrFetchPhotoUrlAsync(
                cacheKey,
                recipeId,
                source: "user",
                fileName: userPhoto.FileName,
                contentType: string.IsNullOrWhiteSpace(userPhoto.ContentType) ? "image/webp" : userPhoto.ContentType,
                kind: string.IsNullOrWhiteSpace(userPhoto.Kind) ? "full" : userPhoto.Kind,
                w: userPhoto.W,
                h: userPhoto.H,
                expectedSha1: userPhoto.Sha1,
                ct);

            return url is not null
                ? new ResolvedPhoto(url, string.IsNullOrWhiteSpace(userPhoto.Kind) ? "full" : userPhoto.Kind, userPhoto.W, userPhoto.H, IsUserPhoto: true)
                : null;
        }

        // 2. Sinon photo issue du livre Mac
        if (state.PhotoManifest.TryGetValue(recipeId, out var bookPhoto))
        {
            var cacheKey = $"book:{recipeId}";
            var url = await GetOrFetchPhotoUrlAsync(
                cacheKey,
                recipeId,
                source: "book",
                fileName: bookPhoto.File,
                contentType: "image/webp",
                kind: string.IsNullOrWhiteSpace(bookPhoto.Kind) ? "full" : bookPhoto.Kind,
                w: bookPhoto.W,
                h: bookPhoto.H,
                expectedSha1: bookPhoto.Sha1 ?? string.Empty,
                ct);

            return url is not null
                ? new ResolvedPhoto(url, string.IsNullOrWhiteSpace(bookPhoto.Kind) ? "full" : bookPhoto.Kind, bookPhoto.W, bookPhoto.H, IsUserPhoto: false)
                : null;
        }

        return null;
    }

    public async Task<int> PrefetchAllMissingPhotosAsync(
        IProgress<PhotoPrefetchProgress>? progress = null,
        CancellationToken ct = default)
    {
        var token = await auth.GetAccessTokenAsync(interactive: false);
        if (string.IsNullOrWhiteSpace(token))
        {
            return 0;
        }

        var targets = GetAllRecipeIdsWithPhoto().ToList();
        var completed = 0;
        var downloaded = 0;

        foreach (var id in targets)
        {
            ct.ThrowIfCancellationRequested();

            var before = await HasFreshCachedPhotoAsync(id);
            var resolved = await GetDisplayPhotoAsync(id, ct);
            completed++;
            if (!before && resolved is not null)
            {
                downloaded++;
            }

            progress?.Report(new PhotoPrefetchProgress(completed, targets.Count, downloaded));
        }

        return downloaded;
    }

    public void InvalidateDriveIndexes()
    {
        _bookDriveIndex = null;
        _userDriveIndex = null;
    }

    private async Task<bool> HasFreshCachedPhotoAsync(string recipeId)
    {
        if (state.Changes.UserPhotos.TryGetValue(recipeId, out var userPhoto) && !userPhoto.IsDeleted)
        {
            var rec = await repository.GetPhotoBlobAsync($"user:{recipeId}");
            return rec is not null && (string.IsNullOrEmpty(userPhoto.Sha1) || rec.Sha1 == userPhoto.Sha1);
        }

        if (state.PhotoManifest.TryGetValue(recipeId, out var bookPhoto))
        {
            var rec = await repository.GetPhotoBlobAsync($"book:{recipeId}");
            return rec is not null && (string.IsNullOrEmpty(bookPhoto.Sha1) || rec.Sha1 == bookPhoto.Sha1);
        }

        return true;
    }

    private async Task<string?> GetOrFetchPhotoUrlAsync(
        string cacheKey,
        string recipeId,
        string source,
        string fileName,
        string contentType,
        string kind,
        int w,
        int h,
        string expectedSha1,
        CancellationToken ct)
    {
        var cached = await repository.GetPhotoBlobAsync(cacheKey);
        if (cached is not null && (string.IsNullOrEmpty(expectedSha1) || string.Equals(cached.Sha1, expectedSha1, StringComparison.Ordinal)))
        {
            return await repository.GetPhotoObjectUrlAsync(cacheKey);
        }

        var token = await auth.GetAccessTokenAsync(interactive: false);
        if (string.IsNullOrWhiteSpace(token))
        {
            // Hors-ligne : renvoie l'ancienne photo en cache si elle existe, sinon repli SVG
            return cached is not null ? await repository.GetPhotoObjectUrlAsync(cacheKey) : null;
        }

        try
        {
            var index = await EnsureDrivePhotoIndexAsync(token, source, ct);
            if (!index.TryGetValue(fileName, out var driveFile))
            {
                return cached is not null ? await repository.GetPhotoObjectUrlAsync(cacheKey) : null;
            }

            var bytes = await drive.DownloadBytesAsync(token, driveFile.Id, ct);
            await repository.SavePhotoBlobAsync(new CachedPhotoRecord(
                CacheKey: cacheKey,
                RecipeId: recipeId,
                Source: source,
                ContentType: contentType,
                Kind: kind,
                W: w,
                H: h,
                Sha1: expectedSha1,
                Bytes: bytes,
                PendingUpload: false));

            return await repository.GetPhotoObjectUrlAsync(cacheKey);
        }
        catch (GoogleDriveUnauthorizedException)
        {
            await auth.InvalidateTokenAsync();
            return cached is not null ? await repository.GetPhotoObjectUrlAsync(cacheKey) : null;
        }
        catch (Exception)
        {
            return cached is not null ? await repository.GetPhotoObjectUrlAsync(cacheKey) : null;
        }
    }

    private async Task<Dictionary<string, DriveFileInfo>> EnsureDrivePhotoIndexAsync(
        string token,
        string source,
        CancellationToken ct)
    {
        if (source == "user" && _userDriveIndex is not null)
        {
            return _userDriveIndex;
        }

        if (source == "book" && _bookDriveIndex is not null)
        {
            return _bookDriveIndex;
        }

        var rootId = await drive.EnsureFolderAsync(token, GoogleDriveSyncService.RootFolderName, ct: ct);
        var subName = source == "user" ? GoogleDriveSyncService.UserPhotosFolderName : "photos";
        var folderId = await drive.EnsureFolderAsync(token, subName, rootId, ct);
        var files = await drive.ListFilesInFolderAsync(token, folderId, ct);
        var dict = files.ToDictionary(f => f.Name, StringComparer.Ordinal);

        if (source == "user")
        {
            _userDriveIndex = dict;
        }
        else
        {
            _bookDriveIndex = dict;
        }

        return dict;
    }
}
