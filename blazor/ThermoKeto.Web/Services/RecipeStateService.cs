using System.Text.Json;
using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

/// <summary>
/// État central en mémoire de l'application (recettes matérialisées, favoris, liste de courses, manifeste photos).
/// </summary>
public sealed class RecipeStateService(IRecipeRepository repository)
{
    public const string PhotoManifestMetaKey = "photoManifestJson";

    private List<Recipe> _baseRecipes = [];
    private List<Recipe> _recipes = [];
    private RecipeChangeSet _changes = new();
    private Dictionary<string, PhotoManifestEntry> _photoManifest = new(StringComparer.Ordinal);
    private HashSet<string> _favoriteIds = new(StringComparer.Ordinal);
    private List<ShoppingItem> _shoppingItems = [];
    private Task? _initializeTask;

    public bool IsInitialized { get; private set; }
    public IReadOnlyList<Recipe> BaseRecipes => _baseRecipes;
    public IReadOnlyList<Recipe> Recipes => _recipes;
    public RecipeChangeSet Changes => _changes;
    public IReadOnlyDictionary<string, PhotoManifestEntry> PhotoManifest => _photoManifest;
    public IReadOnlySet<string> FavoriteIds => _favoriteIds;
    public IReadOnlyList<ShoppingItem> ShoppingItems => _shoppingItems;

    public int UncheckedShoppingCount => _shoppingItems.Count(i => !i.IsChecked);

    public event Action? OnChange;
    public event Action? OnPhotoCatalogChanged;

    public Task InitializeAsync()
    {
        if (IsInitialized)
        {
            return Task.CompletedTask;
        }

        _initializeTask ??= InitializeCoreAsync();
        return _initializeTask;
    }

    private async Task InitializeCoreAsync()
    {
        _baseRecipes = (await repository.LoadBaseRecipesAsync()).ToList();
        _changes = await repository.LoadChangesAsync();

        var manifestJson = await repository.LoadMetaAsync(PhotoManifestMetaKey);
        if (!string.IsNullOrWhiteSpace(manifestJson))
        {
            try
            {
                _photoManifest = JsonSerializer.Deserialize<Dictionary<string, PhotoManifestEntry>>(
                    manifestJson,
                    RecipeJsonExchangeService.JsonOptions) ?? new(StringComparer.Ordinal);
            }
            catch (JsonException)
            {
                _photoManifest = new(StringComparer.Ordinal);
            }
        }

        RebuildDerivedState();
        IsInitialized = true;
        NotifyChanged();
    }

    public Recipe? FindById(string id) =>
        _recipes.FirstOrDefault(r => string.Equals(r.Id, id, StringComparison.Ordinal));

    public async Task<Recipe> UpsertRecipeAsync(Recipe recipe, PendingUserPhoto? newPhoto = null)
    {
        var now = DateTimeOffset.UtcNow;
        var clean = RecipeJsonExchangeService.Normalize(recipe);

        if (string.IsNullOrWhiteSpace(clean.Id))
        {
            var baseSlug = RecipeJsonExchangeService.GenerateSlug(clean.Title);
            var candidate = baseSlug;
            var suffix = 2;
            while (_recipes.Any(r => string.Equals(r.Id, candidate, StringComparison.Ordinal)))
            {
                candidate = $"{baseSlug}-{suffix++}";
            }

            clean.Id = candidate;
        }

        _changes.Upserts[clean.Id] = new RecipeUpsert
        {
            UpdatedAtUtc = now,
            Recipe = clean
        };

        if (newPhoto is not null)
        {
            var ext = string.Equals(newPhoto.ContentType, "image/webp", StringComparison.OrdinalIgnoreCase)
                ? "webp"
                : "jpg";
            var fileName = $"{clean.Id}.{ext}";

            await repository.SavePhotoBlobAsync(new CachedPhotoRecord(
                CacheKey: $"user:{clean.Id}",
                RecipeId: clean.Id,
                Source: "user",
                ContentType: newPhoto.ContentType,
                Kind: "full",
                W: newPhoto.Width,
                H: newPhoto.Height,
                Sha1: newPhoto.Sha1,
                Bytes: newPhoto.Bytes,
                PendingUpload: true));

            _changes.UserPhotos[clean.Id] = new UserPhotoEntry
            {
                FileName = fileName,
                ContentType = newPhoto.ContentType,
                Kind = "full",
                W = newPhoto.Width,
                H = newPhoto.Height,
                Sha1 = newPhoto.Sha1,
                UpdatedAtUtc = now,
                IsDeleted = false
            };
        }

        _changes.HasPendingPush = true;
        await repository.SaveChangesAsync(_changes);

        RebuildDerivedState();
        NotifyChanged();
        return clean;
    }

    public async Task DeleteRecipeAsync(string id)
    {
        _changes.Deletes[id] = DateTimeOffset.UtcNow;
        _changes.HasPendingPush = true;
        await repository.SaveChangesAsync(_changes);

        RebuildDerivedState();
        NotifyChanged();
    }

    public async Task RemoveCustomPhotoAsync(string recipeId)
    {
        _changes.UserPhotos[recipeId] = new UserPhotoEntry
        {
            FileName = string.Empty,
            ContentType = string.Empty,
            Kind = "full",
            Sha1 = string.Empty,
            UpdatedAtUtc = DateTimeOffset.UtcNow,
            IsDeleted = true
        };
        _changes.HasPendingPush = true;
        await repository.SaveChangesAsync(_changes);

        NotifyChanged();
    }

    public async Task ToggleFavoriteAsync(string recipeId)
    {
        var currentlyFav = _favoriteIds.Contains(recipeId);
        _changes.Favorites[recipeId] = new FavoriteEntry
        {
            IsFavorite = !currentlyFav,
            UpdatedAtUtc = DateTimeOffset.UtcNow
        };
        _changes.HasPendingPush = true;
        await repository.SaveChangesAsync(_changes);

        RebuildDerivedState();
        NotifyChanged();
    }

    public async Task<int> AddRecipeToShoppingListAsync(Recipe recipe, int targetServings)
    {
        var items = ShoppingListService.BuildItemsFromRecipe(recipe, targetServings, DateTimeOffset.UtcNow);
        foreach (var item in items)
        {
            _changes.ShoppingItems[item.Id] = item;
        }

        if (items.Count > 0)
        {
            _changes.HasPendingPush = true;
            await repository.SaveChangesAsync(_changes);
            RebuildDerivedState();
            NotifyChanged();
        }

        return items.Count;
    }

    public async Task AddManualShoppingItemAsync(string name, double qty, string unit)
    {
        if (string.IsNullOrWhiteSpace(name))
        {
            return;
        }

        var item = ShoppingListService.CreateManualItem(name, qty, unit, DateTimeOffset.UtcNow);
        _changes.ShoppingItems[item.Id] = item;
        _changes.HasPendingPush = true;
        await repository.SaveChangesAsync(_changes);

        RebuildDerivedState();
        NotifyChanged();
    }

    public async Task ToggleShoppingItemAsync(string itemId)
    {
        if (!_changes.ShoppingItems.TryGetValue(itemId, out var item) || item.IsDeleted)
        {
            return;
        }

        item.IsChecked = !item.IsChecked;
        item.UpdatedAtUtc = DateTimeOffset.UtcNow;
        _changes.HasPendingPush = true;
        await repository.SaveChangesAsync(_changes);

        RebuildDerivedState();
        NotifyChanged();
    }

    public async Task RemoveShoppingItemAsync(string itemId)
    {
        if (!_changes.ShoppingItems.TryGetValue(itemId, out var item))
        {
            return;
        }

        item.IsDeleted = true;
        item.UpdatedAtUtc = DateTimeOffset.UtcNow;
        _changes.HasPendingPush = true;
        await repository.SaveChangesAsync(_changes);

        RebuildDerivedState();
        NotifyChanged();
    }

    public async Task ClearCheckedShoppingItemsAsync()
    {
        var now = DateTimeOffset.UtcNow;
        var changed = false;
        foreach (var item in _changes.ShoppingItems.Values)
        {
            if (!item.IsDeleted && item.IsChecked)
            {
                item.IsDeleted = true;
                item.UpdatedAtUtc = now;
                changed = true;
            }
        }

        if (changed)
        {
            _changes.HasPendingPush = true;
            await repository.SaveChangesAsync(_changes);
            RebuildDerivedState();
            NotifyChanged();
        }
    }

    public async Task ClearAllShoppingItemsAsync()
    {
        var now = DateTimeOffset.UtcNow;
        var changed = false;
        foreach (var item in _changes.ShoppingItems.Values)
        {
            if (!item.IsDeleted)
            {
                item.IsDeleted = true;
                item.UpdatedAtUtc = now;
                changed = true;
            }
        }

        if (changed)
        {
            _changes.HasPendingPush = true;
            await repository.SaveChangesAsync(_changes);
            RebuildDerivedState();
            NotifyChanged();
        }
    }

    public async Task ReplaceBaseRecipesAsync(IReadOnlyList<Recipe> recipes)
    {
        _baseRecipes = recipes.Select(RecipeJsonExchangeService.Normalize).ToList();
        await repository.SaveBaseRecipesAsync(_baseRecipes);
        RebuildDerivedState();
        NotifyChanged();
    }

    public async Task ApplyMergedChangesAsync(RecipeChangeSet merged, bool hasPendingPush)
    {
        merged.HasPendingPush = hasPendingPush;
        _changes = merged;
        await repository.SaveChangesAsync(_changes);
        RebuildDerivedState();
        OnPhotoCatalogChanged?.Invoke();
        NotifyChanged();
    }

    public async Task UpdatePhotoManifestAsync(Dictionary<string, PhotoManifestEntry> manifest)
    {
        _photoManifest = new Dictionary<string, PhotoManifestEntry>(manifest, StringComparer.Ordinal);
        var json = JsonSerializer.Serialize(_photoManifest, RecipeJsonExchangeService.JsonOptions);
        await repository.SaveMetaAsync(PhotoManifestMetaKey, json);
        OnPhotoCatalogChanged?.Invoke();
        NotifyChanged();
    }

    public async Task ResetLocalCacheAsync()
    {
        await repository.ClearAllAsync();
        _baseRecipes = [];
        _changes = new RecipeChangeSet();
        _photoManifest = new(StringComparer.Ordinal);
        RebuildDerivedState();
        OnPhotoCatalogChanged?.Invoke();
        NotifyChanged();
    }

    private void RebuildDerivedState()
    {
        _recipes = SyncMerger.MaterializeRecipes(_baseRecipes, _changes).ToList();
        _favoriteIds = SyncMerger.GetActiveFavorites(_changes);
        _shoppingItems = SyncMerger.GetActiveShoppingItems(_changes).ToList();
    }

    private void NotifyChanged() => OnChange?.Invoke();
}
