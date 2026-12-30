using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public sealed class FakeRecipeRepository : IRecipeRepository
{
    public List<Recipe> BaseRecipes { get; set; } = [];
    public RecipeChangeSet Changes { get; set; } = new();
    public Dictionary<string, string> Meta { get; } = new(StringComparer.Ordinal);
    public Dictionary<string, CachedPhotoRecord> Photos { get; } = new(StringComparer.Ordinal);

    public Task<IReadOnlyList<Recipe>> LoadBaseRecipesAsync() =>
        Task.FromResult<IReadOnlyList<Recipe>>(BaseRecipes.Select(r => r.DeepClone()).ToList());

    public Task SaveBaseRecipesAsync(IReadOnlyList<Recipe> recipes)
    {
        BaseRecipes = recipes.Select(r => r.DeepClone()).ToList();
        return Task.CompletedTask;
    }

    public Task<RecipeChangeSet> LoadChangesAsync() => Task.FromResult(Changes);

    public Task SaveChangesAsync(RecipeChangeSet changes)
    {
        Changes = changes;
        return Task.CompletedTask;
    }

    public Task<string?> LoadMetaAsync(string key) =>
        Task.FromResult(Meta.TryGetValue(key, out var val) ? val : null);

    public Task SaveMetaAsync(string key, string value)
    {
        Meta[key] = value;
        return Task.CompletedTask;
    }

    public Task<PhotoMetaDto?> GetPhotoMetaAsync(string cacheKey) =>
        Task.FromResult(Photos.TryGetValue(cacheKey, out var rec)
            ? new PhotoMetaDto
            {
                CacheKey = rec.CacheKey,
                RecipeId = rec.RecipeId,
                Source = rec.Source,
                ContentType = rec.ContentType,
                Kind = rec.Kind,
                W = rec.W,
                H = rec.H,
                Sha1 = rec.Sha1,
                PendingUpload = rec.PendingUpload
            }
            : null);

    public Task<CachedPhotoRecord?> GetPhotoBlobAsync(string cacheKey) =>
        Task.FromResult(Photos.TryGetValue(cacheKey, out var rec) ? rec : null);

    public Task<string?> GetPhotoObjectUrlAsync(string cacheKey) =>
        Task.FromResult(Photos.TryGetValue(cacheKey, out var rec)
            ? $"blob:fake/{rec.CacheKey}?sha1={rec.Sha1}"
            : null);

    public Task SavePhotoBlobAsync(CachedPhotoRecord record)
    {
        Photos[record.CacheKey] = record;
        return Task.CompletedTask;
    }

    public Task<IReadOnlyList<CachedPhotoRecord>> GetPendingPhotoUploadsAsync() =>
        Task.FromResult<IReadOnlyList<CachedPhotoRecord>>(
            Photos.Values.Where(p => p.PendingUpload).ToList());

    public Task MarkPhotoUploadedAsync(string cacheKey)
    {
        if (Photos.TryGetValue(cacheKey, out var rec))
        {
            Photos[cacheKey] = rec with { PendingUpload = false };
        }
        return Task.CompletedTask;
    }

    public Task ClearAllAsync()
    {
        BaseRecipes.Clear();
        Changes = new RecipeChangeSet();
        Meta.Clear();
        Photos.Clear();
        return Task.CompletedTask;
    }
}

public class RecipeStateServiceTests
{
    [Fact]
    public async Task InitializeAndMutations_UpdateRecipesPhotosFavoritesAndShoppingList()
    {
        var repo = new FakeRecipeRepository
        {
            BaseRecipes =
            [
                new Recipe
                {
                    Id = "veloute-brocoli",
                    Title = "Velouté de brocoli",
                    Category = RecipeCategories.SoupesEtPotages,
                    Servings = 4,
                    Ingredients = [new Ingredient { Name = "Brocoli", Qty = 400, Unit = "g" }]
                }
            ]
        };

        var state = new RecipeStateService(repo);
        var changeEvents = 0;
        state.OnChange += () => changeEvents++;

        await state.InitializeAsync();
        Assert.True(state.IsInitialized);
        Assert.Single(state.Recipes);

        // Create new recipe with custom photo
        var customPhoto = new PendingUserPhoto(
            Bytes: [1, 2, 3, 4],
            ContentType: "image/webp",
            Width: 800,
            Height: 600,
            Sha1: "abc123");

        var created = await state.UpsertRecipeAsync(new Recipe
        {
            Title = "Poulet au curry cétogène",
            Category = RecipeCategories.PlatsCetogenes,
            Servings = 2
        }, customPhoto);

        Assert.Equal("poulet-au-curry-cetogene", created.Id);
        Assert.Equal(2, state.Recipes.Count);
        Assert.True(state.Changes.HasPendingPush);
        Assert.True(state.Changes.UserPhotos.ContainsKey(created.Id));
        var pending = await repo.GetPendingPhotoUploadsAsync();
        Assert.Single(pending);
        Assert.Equal($"user:{created.Id}", pending[0].CacheKey);

        // Toggle favorite
        await state.ToggleFavoriteAsync(created.Id);
        Assert.Contains(created.Id, state.FavoriteIds);

        // Add scaled recipe to shopping list, toggle, and clear checked
        await state.AddRecipeToShoppingListAsync(state.Recipes.Single(r => r.Id == "veloute-brocoli"), targetServings: 2);
        var item = Assert.Single(state.ShoppingItems);
        Assert.Equal(200, item.Qty);

        await state.ToggleShoppingItemAsync(item.Id);
        Assert.True(state.ShoppingItems[0].IsChecked);

        await state.ClearCheckedShoppingItemsAsync();
        Assert.Empty(state.ShoppingItems);

        // Delete recipe
        await state.DeleteRecipeAsync("veloute-brocoli");
        Assert.Single(state.Recipes);
        Assert.True(state.Changes.Deletes.ContainsKey("veloute-brocoli"));
        Assert.True(changeEvents >= 5);
    }
}
