using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

public sealed record ResolvedPhoto(string Url, string Kind, int W, int H, bool IsUserPhoto);

public sealed record PhotoPrefetchProgress(int Completed, int Total, int Downloaded);

public sealed record PhotoPrefetchResult(int Downloaded, bool AuthExpired);

/// <summary>
/// Résolution et mise en cache paresseuse des photos (Priorité : Photo utilisateur PWA > Photo livre Mac > Illustration SVG).
/// </summary>
public sealed class PhotoCacheService : IDisposable
{
    private readonly IRecipeRepository _repository;
    private readonly RecipeStateService _state;
    private readonly IGoogleAuthService _auth;
    private readonly IGoogleDriveClient _drive;
    private readonly SemaphoreSlim _indexLock = new(1, 1);

    private Dictionary<string, DriveFileInfo>? _bookDriveIndex;
    private Dictionary<string, DriveFileInfo>? _userDriveIndex;

    public PhotoCacheService(
        IRecipeRepository repository,
        RecipeStateService state,
        IGoogleAuthService auth,
        IGoogleDriveClient drive)
    {
        _repository = repository;
        _state = state;
        _auth = auth;
        _drive = drive;
        _state.OnPhotoCatalogChanged += InvalidateDriveIndexes;
    }

    public HashSet<string> GetAllRecipeIdsWithPhoto()
    {
        var ids = new HashSet<string>(StringComparer.Ordinal);

        foreach (var (id, _) in _state.PhotoManifest)
        {
            if (_state.Changes.UserPhotos.TryGetValue(id, out var userPhoto) && userPhoto.IsDeleted)
            {
                continue;
            }

            ids.Add(id);
        }

        foreach (var (id, userPhoto) in _state.Changes.UserPhotos)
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
        if (_state.Changes.UserPhotos.TryGetValue(recipeId, out var userPhoto))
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
        if (_state.PhotoManifest.TryGetValue(recipeId, out var bookPhoto))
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

    public async Task<PhotoPrefetchResult> PrefetchAllMissingPhotosAsync(
        IProgress<PhotoPrefetchProgress>? progress = null,
        CancellationToken ct = default)
    {
        var token = await _auth.GetAccessTokenAsync(interactive: false);
        if (string.IsNullOrWhiteSpace(token))
        {
            return new PhotoPrefetchResult(0, AuthExpired: true);
        }

        var targets = GetAllRecipeIdsWithPhoto().ToList();
        var completed = 0;
        var downloaded = 0;

        foreach (var id in targets)
        {
            ct.ThrowIfCancellationRequested();

            if (!_auth.IsSignedIn)
            {
                return new PhotoPrefetchResult(downloaded, AuthExpired: true);
            }

            var before = await HasFreshCachedPhotoAsync(id);
            var resolved = await GetDisplayPhotoAsync(id, ct);

            if (!_auth.IsSignedIn)
            {
                return new PhotoPrefetchResult(downloaded, AuthExpired: true);
            }

            completed++;
            if (!before && resolved is not null)
            {
                downloaded++;
            }

            progress?.Report(new PhotoPrefetchProgress(completed, targets.Count, downloaded));
        }

        return new PhotoPrefetchResult(downloaded, AuthExpired: false);
    }

    public void InvalidateDriveIndexes()
    {
        _bookDriveIndex = null;
        _userDriveIndex = null;
    }

    private async Task<bool> HasFreshCachedPhotoAsync(string recipeId)
    {
        if (_state.Changes.UserPhotos.TryGetValue(recipeId, out var userPhoto) && !userPhoto.IsDeleted)
        {
            var meta = await _repository.GetPhotoMetaAsync($"user:{recipeId}");
            return meta is not null && (string.IsNullOrEmpty(userPhoto.Sha1) || meta.Sha1 == userPhoto.Sha1);
        }

        if (_state.PhotoManifest.TryGetValue(recipeId, out var bookPhoto))
        {
            var meta = await _repository.GetPhotoMetaAsync($"book:{recipeId}");
            return meta is not null && (string.IsNullOrEmpty(bookPhoto.Sha1) || meta.Sha1 == bookPhoto.Sha1);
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
        // Vérification légère sur métadonnées uniquement (sans lire les octets du Blob en WASM)
        var cachedMeta = await _repository.GetPhotoMetaAsync(cacheKey);
        if (cachedMeta is not null && (string.IsNullOrEmpty(expectedSha1) || string.Equals(cachedMeta.Sha1, expectedSha1, StringComparison.Ordinal)))
        {
            return await _repository.GetPhotoObjectUrlAsync(cacheKey);
        }

        var token = await _auth.GetAccessTokenAsync(interactive: false);
        if (string.IsNullOrWhiteSpace(token))
        {
            return cachedMeta is not null ? await _repository.GetPhotoObjectUrlAsync(cacheKey) : null;
        }

        try
        {
            var index = await EnsureDrivePhotoIndexAsync(token, source, ct);
            if (!index.TryGetValue(fileName, out var driveFile))
            {
                return cachedMeta is not null ? await _repository.GetPhotoObjectUrlAsync(cacheKey) : null;
            }

            var bytes = await _drive.DownloadBytesAsync(token, driveFile.Id, ct);
            await _repository.SavePhotoBlobAsync(new CachedPhotoRecord(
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

            return await _repository.GetPhotoObjectUrlAsync(cacheKey);
        }
        catch (GoogleDriveUnauthorizedException)
        {
            await _auth.InvalidateTokenAsync();
            return cachedMeta is not null ? await _repository.GetPhotoObjectUrlAsync(cacheKey) : null;
        }
        catch (Exception)
        {
            return cachedMeta is not null ? await _repository.GetPhotoObjectUrlAsync(cacheKey) : null;
        }
    }

    private async Task<Dictionary<string, DriveFileInfo>> EnsureDrivePhotoIndexAsync(
        string token,
        string source,
        CancellationToken ct)
    {
        var existing = source == "user" ? _userDriveIndex : _bookDriveIndex;
        if (existing is not null)
        {
            return existing;
        }

        await _indexLock.WaitAsync(ct);
        try
        {
            existing = source == "user" ? _userDriveIndex : _bookDriveIndex;
            if (existing is not null)
            {
                return existing;
            }

            var rootId = await _drive.EnsureFolderAsync(token, GoogleDriveSyncService.RootFolderName, ct: ct);
            var subName = source == "user" ? GoogleDriveSyncService.UserPhotosFolderName : "photos";
            var folderId = await _drive.EnsureFolderAsync(token, subName, rootId, ct);
            var files = await _drive.ListFilesInFolderAsync(token, folderId, ct);
            var dict = GoogleDriveSyncService.IndexLatestByName(files);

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
        finally
        {
            _indexLock.Release();
        }
    }

    public void Dispose()
    {
        _state.OnPhotoCatalogChanged -= InvalidateDriveIndexes;
        _indexLock.Dispose();
    }
}
