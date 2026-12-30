using Microsoft.JSInterop;

namespace ThermoKeto.Web.Services;

public sealed class PhotoMetaDto
{
    public string CacheKey { get; set; } = string.Empty;
    public string RecipeId { get; set; } = string.Empty;
    public string Source { get; set; } = "book";
    public string ContentType { get; set; } = "image/webp";
    public string Kind { get; set; } = "full";
    public int W { get; set; }
    public int H { get; set; }
    public string Sha1 { get; set; } = string.Empty;
    public bool PendingUpload { get; set; }
}

/// <summary>
/// Pont C# typé vers wwwroot/js/indexedDb.js avec garde JSException (.NET 11 BL0016).
/// </summary>
public sealed class IndexedDbStore(IJSRuntime js)
{
    public Task<string> GetBaseRecipesJsonAsync() =>
        InvokeOrDefaultAsync("ThermoKetoIdb.getBaseRecipesJson", "[]");

    public Task PutBaseRecipesJsonAsync(string json) =>
        InvokeVoidSafeAsync("ThermoKetoIdb.putBaseRecipesJson", json);

    public Task<string?> GetChangesJsonAsync() =>
        InvokeOrDefaultAsync<string?>("ThermoKetoIdb.getChangesJson", null);

    public Task PutChangesJsonAsync(string json) =>
        InvokeVoidSafeAsync("ThermoKetoIdb.putChangesJson", json);

    public Task<string?> GetMetaAsync(string key) =>
        InvokeOrDefaultAsync<string?>("ThermoKetoIdb.getMeta", null, key);

    public Task PutMetaAsync(string key, string value) =>
        InvokeVoidSafeAsync("ThermoKetoIdb.putMeta", key, value);

    public Task<PhotoMetaDto?> GetPhotoMetaAsync(string cacheKey) =>
        InvokeOrDefaultAsync<PhotoMetaDto?>("ThermoKetoIdb.getPhotoRecordMeta", null, cacheKey);

    public Task<byte[]?> GetPhotoBytesAsync(string cacheKey) =>
        InvokeOrDefaultAsync<byte[]?>("ThermoKetoIdb.getPhotoBytes", null, cacheKey);

    public Task<string?> GetPhotoObjectUrlAsync(string cacheKey) =>
        InvokeOrDefaultAsync<string?>("ThermoKetoIdb.getPhotoObjectUrl", null, cacheKey);

    public Task PutPhotoBytesAsync(PhotoMetaDto meta, byte[] bytes) =>
        InvokeVoidSafeAsync("ThermoKetoIdb.putPhotoBytes", meta, bytes);

    public Task<List<PhotoMetaDto>> GetPendingPhotoMetasAsync() =>
        InvokeOrDefaultAsync("ThermoKetoIdb.getPendingPhotoMetas", new List<PhotoMetaDto>());

    public Task MarkPhotoUploadedAsync(string cacheKey) =>
        InvokeVoidSafeAsync("ThermoKetoIdb.markPhotoUploaded", cacheKey);

    public Task ClearAllAsync() =>
        InvokeVoidSafeAsync("ThermoKetoIdb.clearAll");

    private async Task<T> InvokeOrDefaultAsync<T>(string identifier, T fallback, params object?[] args)
    {
        try
        {
            return await js.InvokeAsync<T>(identifier, args);
        }
        catch (JSException)
        {
            return fallback;
        }
    }

    private async Task InvokeVoidSafeAsync(string identifier, params object?[] args)
    {
        try
        {
            await js.InvokeVoidAsync(identifier, args);
        }
        catch (JSException)
        {
            // Mode navigation privée ou quota IndexedDB dépassé : ne pas planter l'interface.
        }
    }
}
