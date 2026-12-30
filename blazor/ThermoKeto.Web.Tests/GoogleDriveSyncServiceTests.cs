using System.Text;
using System.Text.Json;
using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

internal sealed class FakeGoogleAuthService : IGoogleAuthService
{
    public string? ClientId { get; set; } = "fake-client-id";
    public string? Token { get; set; } = "valid-token";
    public bool IsConfigured => !string.IsNullOrWhiteSpace(ClientId);
    public bool IsSignedIn => !string.IsNullOrWhiteSpace(Token);
    public event Action? OnAuthStateChanged;

    public Task InitializeAsync() => Task.CompletedTask;
    public Task<string?> GetClientIdAsync() => Task.FromResult(ClientId);
    public Task SetClientIdAsync(string clientId)
    {
        ClientId = clientId;
        OnAuthStateChanged?.Invoke();
        return Task.CompletedTask;
    }

    public Task<string?> GetAccessTokenAsync(bool interactive) => Task.FromResult(Token);

    public Task InvalidateTokenAsync()
    {
        Token = null;
        OnAuthStateChanged?.Invoke();
        return Task.CompletedTask;
    }

    public Task SignOutAsync() => InvalidateTokenAsync();
}

internal sealed class FakeGoogleDriveClient : IGoogleDriveClient
{
    public Dictionary<string, (string FolderId, string Name, byte[] Content, string Md5, string Modified)> Files { get; } = new(StringComparer.Ordinal);
    public List<string> CallLog { get; } = [];
    public bool Throw401 { get; set; }

    public Task<string> EnsureFolderAsync(string token, string folderName, string? parentId = null, CancellationToken ct = default)
    {
        if (Throw401) throw new GoogleDriveUnauthorizedException();
        var id = parentId is null ? $"folder:{folderName}" : $"{parentId}/{folderName}";
        return Task.FromResult(id);
    }

    public Task<IReadOnlyList<DriveFileInfo>> ListFilesInFolderAsync(string token, string folderId, CancellationToken ct = default)
    {
        if (Throw401) throw new GoogleDriveUnauthorizedException();
        var list = Files
            .Where(kv => kv.Value.FolderId == folderId)
            .Select(kv => new DriveFileInfo(kv.Key, kv.Value.Name, kv.Value.Md5, kv.Value.Modified))
            .ToList();
        return Task.FromResult<IReadOnlyList<DriveFileInfo>>(list);
    }

    public Task<string> DownloadTextAsync(string token, string fileId, CancellationToken ct = default)
    {
        if (Throw401) throw new GoogleDriveUnauthorizedException();
        CallLog.Add($"download:{Files[fileId].Name}");
        return Task.FromResult(Encoding.UTF8.GetString(Files[fileId].Content));
    }

    public Task<byte[]> DownloadBytesAsync(string token, string fileId, CancellationToken ct = default)
    {
        if (Throw401) throw new GoogleDriveUnauthorizedException();
        CallLog.Add($"download-bin:{Files[fileId].Name}");
        return Task.FromResult(Files[fileId].Content);
    }

    public Task<DriveFileInfo> UploadFileAsync(
        string token,
        string folderId,
        string fileName,
        string contentType,
        byte[] content,
        string? existingFileId = null,
        CancellationToken ct = default)
    {
        if (Throw401) throw new GoogleDriveUnauthorizedException();
        CallLog.Add($"upload:{folderId}/{fileName}");
        var id = existingFileId ?? $"file:{folderId}/{fileName}";
        var md5 = $"md5-{content.Length}";
        var mod = DateTimeOffset.UtcNow.ToString("O");
        Files[id] = (folderId, fileName, content, md5, mod);
        return Task.FromResult(new DriveFileInfo(id, fileName, md5, mod));
    }
}

public class GoogleDriveSyncServiceTests
{
    [Fact]
    public async Task SyncAsync_SkipsUnchangedBase_UploadsPendingUserPhotosBeforeChanges_AndMergesRemote()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        // Local recipe creation with pending photo
        var photo = new PendingUserPhoto([9, 8, 7], "image/webp", 640, 480, "sha-local-photo");
        var created = await state.UpsertRecipeAsync(new Recipe
        {
            Title = "Ma recette iPhone",
            Category = RecipeCategories.PlatsCetogenes
        }, photo);

        var drive = new FakeGoogleDriveClient();
        var baseRecipesJson = RecipeJsonExchangeService.SerializeRecipes([
            new Recipe { Id = "mac-soupe", Title = "Soupe Mac", Category = RecipeCategories.SoupesEtPotages }
        ]);
        drive.Files["f-base"] = ("folder:ThermoKeto", "recipes-base.json", Encoding.UTF8.GetBytes(baseRecipesJson), "md5-base-1", "2026-12-30T08:00:00Z");

        var remoteChanges = new RecipeChangeSet
        {
            Favorites = { ["mac-soupe"] = new FavoriteEntry { IsFavorite = true, UpdatedAtUtc = DateTimeOffset.UtcNow } }
        };
        var remoteChangesJson = JsonSerializer.Serialize(remoteChanges, RecipeJsonExchangeService.JsonOptions);
        drive.Files["f-changes"] = ("folder:ThermoKeto", "recipes-changes.json", Encoding.UTF8.GetBytes(remoteChangesJson), "md5-ch-1", "2026-12-30T08:05:00Z");

        var auth = new FakeGoogleAuthService();
        var sync = new GoogleDriveSyncService(auth, drive, repo, state);

        var status1 = await sync.SyncAsync(interactive: false);

        Assert.Equal(SyncState.Synced, status1.State);
        Assert.Equal(2, state.Recipes.Count);
        Assert.Contains("mac-soupe", state.FavoriteIds);
        Assert.False(state.Changes.HasPendingPush);
        Assert.Empty(await repo.GetPendingPhotoUploadsAsync());

        // Verify photo uploaded BEFORE recipes-changes.json
        var photoUploadIdx = drive.CallLog.IndexOf($"upload:folder:ThermoKeto/user-photos/{created.Id}.webp");
        var changesUploadIdx = drive.CallLog.IndexOf("upload:folder:ThermoKeto/recipes-changes.json");
        Assert.True(photoUploadIdx >= 0);
        Assert.True(changesUploadIdx > photoUploadIdx);

        // Second sync with same checksum must skip downloading recipes-base.json
        drive.CallLog.Clear();
        var status2 = await sync.SyncAsync(interactive: false);
        Assert.Equal(SyncState.Synced, status2.State);
        Assert.DoesNotContain("download:recipes-base.json", drive.CallLog);
    }

    [Fact]
    public async Task SyncAsync_On401_PreservesLocalEditsAndPendingPhotos_ThenFlushesAfterReconnect()
    {
        var repo = new FakeRecipeRepository();
        var state = new RecipeStateService(repo);
        await state.InitializeAsync();

        await state.UpsertRecipeAsync(new Recipe
        {
            Title = "Recette hors-ligne",
            Category = RecipeCategories.Autres
        }, new PendingUserPhoto([1, 2], "image/webp", 400, 300, "sha-1"));

        var auth = new FakeGoogleAuthService { Token = "expired-token" };
        var drive = new FakeGoogleDriveClient { Throw401 = true };
        var sync = new GoogleDriveSyncService(auth, drive, repo, state);

        var failed = await sync.SyncAsync(interactive: false);

        Assert.Equal(SyncState.NeedsReconnect, failed.State);
        Assert.False(auth.IsSignedIn);
        Assert.True(state.Changes.HasPendingPush);
        Assert.Single(state.Recipes);
        Assert.Single(await repo.GetPendingPhotoUploadsAsync());

        // Reconnect and retry
        auth.Token = "fresh-token";
        drive.Throw401 = false;
        var recovered = await sync.SyncAsync(interactive: false);

        Assert.Equal(SyncState.Synced, recovered.State);
        Assert.False(state.Changes.HasPendingPush);
        Assert.Empty(await repo.GetPendingPhotoUploadsAsync());
    }
}
