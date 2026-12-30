using System.Text;
using System.Text.Json;
using Bunit;
using Microsoft.Extensions.DependencyInjection;
using Radzen;
using ThermoKeto.Web.Components;
using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public sealed class ReviewFixTests : BunitContext
{
    [Fact]
    public void Critical1_ResizedImageDto_DeserializesBase64BytesFromJsBridge()
    {
        // Browser JS must send base64 string (not Uint8Array object {"0":1,...}) so System.Text.Json decodes byte[] cleanly.
        const string json = """{"bytes":"AQIDBA==","contentType":"image/webp","width":800,"height":600,"sha1":"abc"}""";
        var dto = JsonSerializer.Deserialize<ResizedImageDto>(json, RecipeJsonExchangeService.JsonOptions);

        Assert.NotNull(dto);
        Assert.Equal([1, 2, 3, 4], dto!.Bytes);
    }

    [Fact]
    public async Task Critical3_RecipePhotoBanner_RefreshesWhenUserReplacesOrRemovesPhoto()
    {
        JSInterop.Mode = JSRuntimeMode.Loose;
        Services.AddRadzenComponents();
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        var auth = new FakeGoogleAuthService();
        var drive = new FakeGoogleDriveClient();
        Services.AddSingleton<IRecipeRepository>(repo);
        Services.AddSingleton(state);
        Services.AddSingleton<IGoogleAuthService>(auth);
        Services.AddSingleton<IGoogleDriveClient>(drive);
        Services.AddSingleton<BrowserBridgeService>();
        Services.AddSingleton<GoogleDriveSyncService>();
        Services.AddSingleton<PhotoCacheService>();

        var recipe = new Recipe { Id = "r-live", Title = "Plat test", Category = RecipeCategories.PlatsCetogenes };
        repo.BaseRecipes = [recipe];
        await state.InitializeAsync();

        var cut = Render<RecipePhotoBanner>(p => p
            .Add(x => x.Recipe, recipe)
            .Add(x => x.Compact, false));

        // Initially SVG fallback
        Assert.NotEmpty(cut.FindAll("svg.tk-dish-svg"));

        // User attaches a custom photo -> banner MUST refresh without navigating away
        await cut.InvokeAsync(() => state.UpsertRecipeAsync(
            recipe,
            new PendingUserPhoto([1, 2, 3], "image/webp", 640, 480, "sha-new")));

        cut.WaitForAssertion(() => Assert.NotEmpty(cut.FindAll(".tk-photo-full")));

        // User removes custom photo -> banner MUST revert back to SVG immediately
        await cut.InvokeAsync(() => state.RemoveCustomPhotoAsync(recipe.Id));
        cut.WaitForAssertion(() => Assert.NotEmpty(cut.FindAll("svg.tk-dish-svg")));
    }

    [Fact]
    public async Task Critical4_SyncAsync_PreservesLocalEditMadeConcurrentlyDuringUpload()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        var auth = new FakeGoogleAuthService();
        var tcs = new TaskCompletionSource<bool>();
        var drive = new HookedUploadDriveClient(onUploadChanges: async () =>
        {
            // Simulate user toggling a favorite WHILE SyncAsync is awaiting UploadFileAsync
            await state.ToggleFavoriteAsync("concurrent-fav");
            tcs.TrySetResult(true);
        });

        var sync = new GoogleDriveSyncService(auth, drive, repo, state);
        await sync.SyncAsync(interactive: false);
        await tcs.Task;

        // Concurrent favorite MUST NOT be wiped out, and HasPendingPush MUST stay true!
        Assert.Contains("concurrent-fav", state.FavoriteIds);
        Assert.True(state.Changes.HasPendingPush);
    }

    [Fact]
    public async Task Important5_PhotoCache_InvalidatesDriveIndexWhenManifestUpdates()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        var drive = new FakeGoogleDriveClient();
        var auth = new FakeGoogleAuthService();
        var cache = new PhotoCacheService(repo, state, auth, drive);

        // First call caches an empty photos/ folder index
        await state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["new-dish"] = new() { File = "new-dish.webp", Kind = "full", W = 600, H = 600, Sha1 = "s1" }
        });
        Assert.Null(await cache.GetDisplayPhotoAsync("new-dish"));

        // Now Mac uploads the photo AND refreshes manifest -> cache index MUST be invalidated automatically
        drive.Files["f-new"] = ("folder:ThermoKeto/photos", "new-dish.webp", [5, 6, 7], "m", "2026-12-30T09:00:00Z");
        await state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["new-dish"] = new() { File = "new-dish.webp", Kind = "full", W = 600, H = 600, Sha1 = "s2" }
        });

        var resolved = await cache.GetDisplayPhotoAsync("new-dish");
        Assert.NotNull(resolved);
    }

    [Fact]
    public async Task Important6_PhotoCache_SerializesDriveIndexListingAndUsesMetaWithoutBlobRead()
    {
        var repo = new CountingPhotoRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        var manifest = new Dictionary<string, PhotoManifestEntry>();
        var drive = new CountingDriveClient();
        for (var i = 0; i < 6; i++)
        {
            var id = $"r-{i}";
            manifest[id] = new PhotoManifestEntry { File = $"{id}.webp", Kind = "full", W = 400, H = 400, Sha1 = $"sha-{i}" };
            drive.Files[$"f-{i}"] = ("folder:ThermoKeto/photos", $"{id}.webp", [1, 2], "m", "2026-12-30T09:00:00Z");
        }
        await state.UpdatePhotoManifestAsync(manifest);

        var cache = new PhotoCacheService(repo, state, new FakeGoogleAuthService(), drive);

        // 6 concurrent card renders must list the Drive photos/ folder only ONCE
        await Task.WhenAll(Enumerable.Range(0, 6).Select(i => cache.GetDisplayPhotoAsync($"r-{i}")));
        Assert.Equal(1, drive.ListCalls);

        // Subsequent cache hit must NOT call GetPhotoBlobAsync (uses lightweight metadata check instead)
        repo.FullBlobReads = 0;
        var cached = await cache.GetDisplayPhotoAsync("r-0");
        Assert.NotNull(cached);
        Assert.Equal(0, repo.FullBlobReads);
    }

    [Fact]
    public async Task Important7_PartialNullElementsAndMalformedRemoteBaseJson_AreHandledGracefully()
    {
        // Null element inside ingredients/steps must not throw NullReferenceException
        const string jsonWithNulls = """[{"id":"r1","title":"Test","category":"Autres","ingredients":[null,{"name":"Sel","qty":0,"unit":"QS"}],"steps":[null,{"instruction":"Mixer"}]}]""";
        var parsed = RecipeJsonExchangeService.DeserializeRecipes(jsonWithNulls);
        Assert.Null(parsed.Error);
        var r = Assert.Single(parsed.Recipes);
        Assert.Single(r.Ingredients);
        Assert.Single(r.Steps);

        // Partial Recipe inside RecipeChangeSet must not crash SyncMerger.Merge
        var partialChangeSet = new RecipeChangeSet
        {
            Upserts =
            {
                ["r1"] = new RecipeUpsert
                {
                    UpdatedAtUtc = DateTimeOffset.UtcNow,
                    Recipe = new Recipe { Id = "r1", Title = "Partiel", Nutrition = null!, Ingredients = null!, Steps = null!, Tags = null! }
                }
            }
        };
        var merged = SyncMerger.Merge(new RecipeChangeSet(), partialChangeSet);
        Assert.NotNull(merged.Merged.Upserts["r1"].Recipe.Nutrition);

        // Malformed recipes-base.json on Drive must produce SyncState.Error, NOT Synced
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();
        var drive = new FakeGoogleDriveClient();
        drive.Files["f-bad"] = ("folder:ThermoKeto", "recipes-base.json", Encoding.UTF8.GetBytes("{corrupt"), "md5-bad", "2026-12-30T09:00:00Z");
        var sync = new GoogleDriveSyncService(new FakeGoogleAuthService(), drive, repo, state);

        var status = await sync.SyncAsync(interactive: false);
        Assert.Equal(SyncState.Error, status.State);
    }

    [Fact]
    public async Task Important8_DuplicateDriveFilenames_DoNotCrashSyncAndPickNewest()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        var drive = new DuplicateFilesDriveClient();
        var sync = new GoogleDriveSyncService(new FakeGoogleAuthService(), drive, repo, state);

        var status = await sync.SyncAsync(interactive: false);

        Assert.Equal(SyncState.Synced, status.State);
        var recipe = Assert.Single(state.Recipes);
        Assert.Equal("Version récente", recipe.Title);
    }

    [Fact]
    public async Task Important10_PrefetchPhotos_StopsImmediatelyOn401AndReportsAuthExpired()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();
        await state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["r1"] = new() { File = "r1.webp", Kind = "full", W = 400, H = 400, Sha1 = "s1" },
            ["r2"] = new() { File = "r2.webp", Kind = "full", W = 400, H = 400, Sha1 = "s2" }
        });

        var auth = new FakeGoogleAuthService();
        var drive = new FakeGoogleDriveClient { Throw401 = true };
        var cache = new PhotoCacheService(repo, state, auth, drive);

        var result = await cache.PrefetchAllMissingPhotosAsync();

        Assert.True(result.AuthExpired);
        Assert.Equal(0, result.Downloaded);
        Assert.False(auth.IsSignedIn);
    }

    [Fact]
    public async Task Important12_RecipeStateInitializeAsync_IsIdempotentUnderConcurrency()
    {
        var repo = new SlowInitRepository();
        var state = new RecipeStateService(repo);

        await Task.WhenAll(state.InitializeAsync(), state.InitializeAsync(), state.InitializeAsync());

        Assert.Equal(1, repo.LoadBaseCalls);
    }

    private sealed class HookedUploadDriveClient(Func<Task> onUploadChanges) : IGoogleDriveClient
    {
        private readonly FakeGoogleDriveClient _inner = new();
        public Task<string> EnsureFolderAsync(string token, string folderName, string? parentId = null, CancellationToken ct = default) =>
            _inner.EnsureFolderAsync(token, folderName, parentId, ct);
        public Task<IReadOnlyList<DriveFileInfo>> ListFilesInFolderAsync(string token, string folderId, CancellationToken ct = default) =>
            _inner.ListFilesInFolderAsync(token, folderId, ct);
        public Task<string> DownloadTextAsync(string token, string fileId, CancellationToken ct = default) =>
            _inner.DownloadTextAsync(token, fileId, ct);
        public Task<byte[]> DownloadBytesAsync(string token, string fileId, CancellationToken ct = default) =>
            _inner.DownloadBytesAsync(token, fileId, ct);
        public async Task<DriveFileInfo> UploadFileAsync(string token, string folderId, string fileName, string contentType, byte[] content, string? existingFileId = null, CancellationToken ct = default)
        {
            if (fileName == GoogleDriveSyncService.ChangesFileName)
            {
                await onUploadChanges();
            }
            return await _inner.UploadFileAsync(token, folderId, fileName, contentType, content, existingFileId, ct);
        }
    }

    private sealed class CountingDriveClient : IGoogleDriveClient
    {
        private readonly FakeGoogleDriveClient _inner = new();
        public Dictionary<string, (string FolderId, string Name, byte[] Content, string Md5, string Modified)> Files => _inner.Files;
        public int ListCalls { get; private set; }

        public Task<string> EnsureFolderAsync(string token, string folderName, string? parentId = null, CancellationToken ct = default) =>
            _inner.EnsureFolderAsync(token, folderName, parentId, ct);
        public async Task<IReadOnlyList<DriveFileInfo>> ListFilesInFolderAsync(string token, string folderId, CancellationToken ct = default)
        {
            await Task.Delay(15, ct);
            ListCalls++;
            return await _inner.ListFilesInFolderAsync(token, folderId, ct);
        }
        public Task<string> DownloadTextAsync(string token, string fileId, CancellationToken ct = default) =>
            _inner.DownloadTextAsync(token, fileId, ct);
        public Task<byte[]> DownloadBytesAsync(string token, string fileId, CancellationToken ct = default) =>
            _inner.DownloadBytesAsync(token, fileId, ct);
        public Task<DriveFileInfo> UploadFileAsync(string token, string folderId, string fileName, string contentType, byte[] content, string? existingFileId = null, CancellationToken ct = default) =>
            _inner.UploadFileAsync(token, folderId, fileName, contentType, content, existingFileId, ct);
    }

    private sealed class CountingPhotoRepository : IRecipeRepository
    {
        private readonly FakeRecipeRepository _inner = new();
        public int FullBlobReads { get; set; }

        public Task<IReadOnlyList<Recipe>> LoadBaseRecipesAsync() => _inner.LoadBaseRecipesAsync();
        public Task SaveBaseRecipesAsync(IReadOnlyList<Recipe> recipes) => _inner.SaveBaseRecipesAsync(recipes);
        public Task<RecipeChangeSet> LoadChangesAsync() => _inner.LoadChangesAsync();
        public Task SaveChangesAsync(RecipeChangeSet changes) => _inner.SaveChangesAsync(changes);
        public Task<string?> LoadMetaAsync(string key) => _inner.LoadMetaAsync(key);
        public Task SaveMetaAsync(string key, string value) => _inner.SaveMetaAsync(key, value);
        public Task<PhotoMetaDto?> GetPhotoMetaAsync(string cacheKey) => _inner.GetPhotoMetaAsync(cacheKey);
        public Task<CachedPhotoRecord?> GetPhotoBlobAsync(string cacheKey)
        {
            FullBlobReads++;
            return _inner.GetPhotoBlobAsync(cacheKey);
        }
        public Task<string?> GetPhotoObjectUrlAsync(string cacheKey) => _inner.GetPhotoObjectUrlAsync(cacheKey);
        public Task SavePhotoBlobAsync(CachedPhotoRecord record) => _inner.SavePhotoBlobAsync(record);
        public Task<IReadOnlyList<CachedPhotoRecord>> GetPendingPhotoUploadsAsync() => _inner.GetPendingPhotoUploadsAsync();
        public Task MarkPhotoUploadedAsync(string cacheKey) => _inner.MarkPhotoUploadedAsync(cacheKey);
        public Task ClearAllAsync() => _inner.ClearAllAsync();
    }

    private sealed class DuplicateFilesDriveClient : IGoogleDriveClient
    {
        private readonly string _oldJson = RecipeJsonExchangeService.SerializeRecipes([new Recipe { Id = "r1", Title = "Ancienne version", Category = RecipeCategories.Autres }]);
        private readonly string _newJson = RecipeJsonExchangeService.SerializeRecipes([new Recipe { Id = "r1", Title = "Version récente", Category = RecipeCategories.Autres }]);

        public Task<string> EnsureFolderAsync(string token, string folderName, string? parentId = null, CancellationToken ct = default) => Task.FromResult("root");
        public Task<IReadOnlyList<DriveFileInfo>> ListFilesInFolderAsync(string token, string folderId, CancellationToken ct = default) =>
            Task.FromResult<IReadOnlyList<DriveFileInfo>>(
            [
                new DriveFileInfo("f-old", "recipes-base.json", "md5-old", "2026-12-29T10:00:00Z"),
                new DriveFileInfo("f-new", "recipes-base.json", "md5-new", "2026-12-30T10:00:00Z")
            ]);
        public Task<string> DownloadTextAsync(string token, string fileId, CancellationToken ct = default) =>
            Task.FromResult(fileId == "f-new" ? _newJson : _oldJson);
        public Task<byte[]> DownloadBytesAsync(string token, string fileId, CancellationToken ct = default) => Task.FromResult(Array.Empty<byte>());
        public Task<DriveFileInfo> UploadFileAsync(string token, string folderId, string fileName, string contentType, byte[] content, string? existingFileId = null, CancellationToken ct = default) =>
            Task.FromResult(new DriveFileInfo(existingFileId ?? "f-up", fileName, "md5", "2026-12-30T11:00:00Z"));
    }

    private sealed class SlowInitRepository : IRecipeRepository
    {
        private readonly FakeRecipeRepository _inner = new();
        public int LoadBaseCalls { get; private set; }

        public async Task<IReadOnlyList<Recipe>> LoadBaseRecipesAsync()
        {
            LoadBaseCalls++;
            await Task.Delay(25);
            return await _inner.LoadBaseRecipesAsync();
        }
        public Task SaveBaseRecipesAsync(IReadOnlyList<Recipe> recipes) => _inner.SaveBaseRecipesAsync(recipes);
        public Task<RecipeChangeSet> LoadChangesAsync() => _inner.LoadChangesAsync();
        public Task SaveChangesAsync(RecipeChangeSet changes) => _inner.SaveChangesAsync(changes);
        public Task<string?> LoadMetaAsync(string key) => _inner.LoadMetaAsync(key);
        public Task SaveMetaAsync(string key, string value) => _inner.SaveMetaAsync(key, value);
        public Task<PhotoMetaDto?> GetPhotoMetaAsync(string cacheKey) => _inner.GetPhotoMetaAsync(cacheKey);
        public Task<CachedPhotoRecord?> GetPhotoBlobAsync(string cacheKey) => _inner.GetPhotoBlobAsync(cacheKey);
        public Task<string?> GetPhotoObjectUrlAsync(string cacheKey) => _inner.GetPhotoObjectUrlAsync(cacheKey);
        public Task SavePhotoBlobAsync(CachedPhotoRecord record) => _inner.SavePhotoBlobAsync(record);
        public Task<IReadOnlyList<CachedPhotoRecord>> GetPendingPhotoUploadsAsync() => _inner.GetPendingPhotoUploadsAsync();
        public Task MarkPhotoUploadedAsync(string cacheKey) => _inner.MarkPhotoUploadedAsync(cacheKey);
        public Task ClearAllAsync() => _inner.ClearAllAsync();
    }
}
