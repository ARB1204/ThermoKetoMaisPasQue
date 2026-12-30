using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public class PhotoCacheServiceTests
{
    [Fact]
    public async Task GetDisplayPhotoAsync_UserPhotoOverridesBookPhoto_AndDeletedHidesBookPhoto()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        await state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["r1"] = new() { File = "r1.webp", Kind = "thumb", W = 120, H = 90, Sha1 = "book-sha-1" }
        });

        var drive = new FakeGoogleDriveClient();
        drive.Files["book-f1"] = ("folder:ThermoKeto/photos", "r1.webp", [10, 20], "m1", "2026-12-30T08:00:00Z");
        var auth = new FakeGoogleAuthService();
        var cache = new PhotoCacheService(repo, state, auth, drive);

        // 1. Downloads book photo from Drive and caches it
        var fromBook = await cache.GetDisplayPhotoAsync("r1");
        Assert.NotNull(fromBook);
        Assert.Equal("thumb", fromBook.Kind);
        Assert.Single(drive.CallLog);

        // 2. Second call hits IndexedDB cache (no Drive download)
        var cachedBook = await cache.GetDisplayPhotoAsync("r1");
        Assert.NotNull(cachedBook);
        Assert.Single(drive.CallLog);

        // 3. Custom user photo overrides book photo
        await state.UpsertRecipeAsync(
            new Recipe { Id = "r1", Title = "R1", Category = RecipeCategories.Autres },
            new PendingUserPhoto([30, 40], "image/webp", 800, 600, "user-sha-1"));

        var fromUser = await cache.GetDisplayPhotoAsync("r1");
        Assert.NotNull(fromUser);
        Assert.Equal("full", fromUser.Kind);
        Assert.Contains("user:r1", fromUser.Url);

        // 4. Deleting custom photo hides book photo even after Mac re-syncs manifest
        await state.RemoveCustomPhotoAsync("r1");
        await state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["r1"] = new() { File = "r1.webp", Kind = "thumb", W = 120, H = 90, Sha1 = "book-sha-2" }
        });

        var hidden = await cache.GetDisplayPhotoAsync("r1");
        Assert.Null(hidden);
        Assert.DoesNotContain("r1", cache.GetAllRecipeIdsWithPhoto());
    }

    [Fact]
    public async Task GetDisplayPhotoAsync_RedownloadsOnSha1Change_AndReturnsNullWhenOfflineWithoutCache()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        await state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["r2"] = new() { File = "r2.webp", Kind = "full", W = 600, H = 800, Sha1 = "sha-v1" }
        });

        var auth = new FakeGoogleAuthService { Token = null }; // Offline / signed out
        var drive = new FakeGoogleDriveClient();
        var cache = new PhotoCacheService(repo, state, auth, drive);

        // Offline and uncached -> graceful null
        Assert.Null(await cache.GetDisplayPhotoAsync("r2"));

        // Online -> downloads v1
        auth.Token = "tok";
        drive.Files["f-r2"] = ("folder:ThermoKeto/photos", "r2.webp", [1, 2, 3], "m", "2026-12-30T08:00:00Z");
        var v1 = await cache.GetDisplayPhotoAsync("r2");
        Assert.NotNull(v1);
        Assert.Single(drive.CallLog);

        // SHA-1 changes -> re-downloads v2
        await state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["r2"] = new() { File = "r2.webp", Kind = "full", W = 600, H = 800, Sha1 = "sha-v2" }
        });
        var v2 = await cache.GetDisplayPhotoAsync("r2");
        Assert.NotNull(v2);
        Assert.Equal(2, drive.CallLog.Count);
    }
}
