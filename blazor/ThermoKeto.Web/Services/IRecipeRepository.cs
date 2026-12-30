using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

public sealed record CachedPhotoRecord(
    string CacheKey,
    string RecipeId,
    string Source,
    string ContentType,
    string Kind,
    int W,
    int H,
    string Sha1,
    byte[] Bytes,
    bool PendingUpload);

public sealed record PendingUserPhoto(
    byte[] Bytes,
    string ContentType,
    int Width,
    int Height,
    string Sha1);

/// <summary>
/// Contrat de persistance locale (implémenté par IndexedDB en production, et en mémoire dans les tests).
/// </summary>
public interface IRecipeRepository
{
    Task<IReadOnlyList<Recipe>> LoadBaseRecipesAsync();
    Task SaveBaseRecipesAsync(IReadOnlyList<Recipe> recipes);

    Task<RecipeChangeSet> LoadChangesAsync();
    Task SaveChangesAsync(RecipeChangeSet changes);

    Task<string?> LoadMetaAsync(string key);
    Task SaveMetaAsync(string key, string value);

    Task<PhotoMetaDto?> GetPhotoMetaAsync(string cacheKey);
    Task<CachedPhotoRecord?> GetPhotoBlobAsync(string cacheKey);
    Task<string?> GetPhotoObjectUrlAsync(string cacheKey);
    Task SavePhotoBlobAsync(CachedPhotoRecord record);
    Task<IReadOnlyList<CachedPhotoRecord>> GetPendingPhotoUploadsAsync();
    Task MarkPhotoUploadedAsync(string cacheKey);

    Task ClearAllAsync();
}
