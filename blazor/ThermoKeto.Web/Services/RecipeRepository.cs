using System.Text.Json;
using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

/// <summary>
/// Persistance IndexedDB des recettes, changements locaux, métadonnées et photos en cache.
/// </summary>
public sealed class RecipeRepository(IndexedDbStore store) : IRecipeRepository
{
    private const string PendingPushMetaKey = "hasPendingPush";

    public async Task<IReadOnlyList<Recipe>> LoadBaseRecipesAsync()
    {
        var json = await store.GetBaseRecipesJsonAsync();
        var result = RecipeJsonExchangeService.DeserializeRecipes(json);
        return result.Recipes;
    }

    public async Task SaveBaseRecipesAsync(IReadOnlyList<Recipe> recipes)
    {
        var json = RecipeJsonExchangeService.SerializeRecipes(recipes);
        await store.PutBaseRecipesJsonAsync(json);
    }

    public async Task<RecipeChangeSet> LoadChangesAsync()
    {
        var json = await store.GetChangesJsonAsync();
        RecipeChangeSet changes;
        if (string.IsNullOrWhiteSpace(json))
        {
            changes = new RecipeChangeSet();
        }
        else
        {
            try
            {
                changes = JsonSerializer.Deserialize<RecipeChangeSet>(json, RecipeJsonExchangeService.JsonOptions)
                    ?? new RecipeChangeSet();
            }
            catch (JsonException)
            {
                changes = new RecipeChangeSet();
            }
        }

        var pending = await store.GetMetaAsync(PendingPushMetaKey);
        changes.HasPendingPush = string.Equals(pending, "true", StringComparison.OrdinalIgnoreCase);
        return changes;
    }

    public async Task SaveChangesAsync(RecipeChangeSet changes)
    {
        var json = JsonSerializer.Serialize(changes, RecipeJsonExchangeService.JsonOptions);
        await store.PutChangesJsonAsync(json);
        await store.PutMetaAsync(PendingPushMetaKey, changes.HasPendingPush ? "true" : "false");
    }

    public async Task<string?> LoadMetaAsync(string key) =>
        await store.GetMetaAsync(key);

    public async Task SaveMetaAsync(string key, string value) =>
        await store.PutMetaAsync(key, value);

    public async Task<PhotoMetaDto?> GetPhotoMetaAsync(string cacheKey) =>
        await store.GetPhotoMetaAsync(cacheKey);

    public async Task<CachedPhotoRecord?> GetPhotoBlobAsync(string cacheKey)
    {
        var meta = await store.GetPhotoMetaAsync(cacheKey);
        if (meta is null)
        {
            return null;
        }

        var bytes = await store.GetPhotoBytesAsync(cacheKey);
        if (bytes is null)
        {
            return null;
        }

        return new CachedPhotoRecord(
            meta.CacheKey,
            meta.RecipeId,
            meta.Source,
            meta.ContentType,
            meta.Kind,
            meta.W,
            meta.H,
            meta.Sha1,
            bytes,
            meta.PendingUpload);
    }

    public async Task<string?> GetPhotoObjectUrlAsync(string cacheKey) =>
        await store.GetPhotoObjectUrlAsync(cacheKey);

    public async Task SavePhotoBlobAsync(CachedPhotoRecord record)
    {
        var dto = new PhotoMetaDto
        {
            CacheKey = record.CacheKey,
            RecipeId = record.RecipeId,
            Source = record.Source,
            ContentType = record.ContentType,
            Kind = record.Kind,
            W = record.W,
            H = record.H,
            Sha1 = record.Sha1,
            PendingUpload = record.PendingUpload
        };
        await store.PutPhotoBytesAsync(dto, record.Bytes);
    }

    public async Task<IReadOnlyList<CachedPhotoRecord>> GetPendingPhotoUploadsAsync()
    {
        var metas = await store.GetPendingPhotoMetasAsync();
        var results = new List<CachedPhotoRecord>(metas.Count);
        foreach (var meta in metas)
        {
            var bytes = await store.GetPhotoBytesAsync(meta.CacheKey);
            if (bytes is null)
            {
                continue;
            }

            results.Add(new CachedPhotoRecord(
                meta.CacheKey,
                meta.RecipeId,
                meta.Source,
                meta.ContentType,
                meta.Kind,
                meta.W,
                meta.H,
                meta.Sha1,
                bytes,
                meta.PendingUpload));
        }

        return results;
    }

    public async Task MarkPhotoUploadedAsync(string cacheKey) =>
        await store.MarkPhotoUploadedAsync(cacheKey);

    public async Task ClearAllAsync() =>
        await store.ClearAllAsync();
}
