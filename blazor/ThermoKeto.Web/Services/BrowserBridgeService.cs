using Microsoft.AspNetCore.Components;
using Microsoft.JSInterop;

namespace ThermoKeto.Web.Services;

public sealed class GoogleTokenResultDto
{
    public string? AccessToken { get; set; }
    public int ExpiresInSec { get; set; }
    public bool Redirected { get; set; }
    public string? Error { get; set; }
}

public sealed class ResizedImageDto
{
    public byte[] Bytes { get; set; } = [];
    public string ContentType { get; set; } = "image/webp";
    public int Width { get; set; }
    public int Height { get; set; }
    public string Sha1 { get; set; } = string.Empty;
}

/// <summary>
/// Pont C# typé vers wwwroot/js/browserBridge.js (OAuth, compression photo, WakeLock, Audio, thème).
/// </summary>
public class BrowserBridgeService(IJSRuntime js)
{
    public virtual Task<bool> DetectIosStandaloneAsync() =>
        InvokeOrDefaultAsync("ThermoKetoBridge.isIosStandalone", false);

    public virtual Task<bool> IsCompactViewportAsync() =>
        InvokeOrDefaultAsync("ThermoKetoBridge.isCompactViewport", false);

    public virtual Task<GoogleTokenResultDto?> ConsumeRedirectTokenAsync() =>
        InvokeOrDefaultAsync<GoogleTokenResultDto?>("ThermoKetoBridge.consumeRedirectToken", null);

    public virtual Task<GoogleTokenResultDto> StartGoogleAuthAsync(string clientId, string scope, bool interactive) =>
        InvokeOrDefaultAsync(
            "ThermoKetoBridge.requestGoogleToken",
            new GoogleTokenResultDto { Error = "Erreur JavaScript OAuth." },
            clientId,
            scope,
            interactive);

    public virtual async Task<ResizedImageDto> ResizeImageAsync(byte[] bytes, string contentType, int maxDimension = 960)
    {
        try
        {
            return await js.InvokeAsync<ResizedImageDto>("ThermoKetoBridge.resizeImage", bytes, contentType, maxDimension);
        }
        catch (JSException ex)
        {
            throw new InvalidOperationException($"Impossible de traiter l'image : {ex.Message}", ex);
        }
    }

    public virtual Task DownloadTextFileAsync(string fileName, string content) =>
        InvokeVoidSafeAsync("ThermoKetoBridge.downloadTextFile", fileName, content);

    public virtual Task UnlockAudioAsync() =>
        InvokeVoidSafeAsync("ThermoKetoBridge.unlockAudio");

    public virtual Task PlayTimerChimeAsync() =>
        InvokeVoidSafeAsync("ThermoKetoBridge.playTimerChime");

    public virtual Task<bool> SetWakeLockAsync(bool enabled) =>
        InvokeOrDefaultAsync("ThermoKetoBridge.setWakeLock", false, enabled);

    public virtual Task<string> GetThemeAsync() =>
        InvokeOrDefaultAsync("ThermoKetoBridge.getTheme", "auto");

    public virtual Task<bool> IsDarkThemeActiveAsync() =>
        InvokeOrDefaultAsync("ThermoKetoBridge.isDarkThemeActive", false);

    public virtual Task SetThemeAsync(string theme) =>
        InvokeVoidSafeAsync("ThermoKetoBridge.setTheme", theme);

    public virtual Task<string?> GetLocalSettingAsync(string key) =>
        InvokeOrDefaultAsync<string?>("ThermoKetoBridge.getLocalSetting", null, key);

    public virtual Task SetLocalSettingAsync(string key, string value) =>
        InvokeVoidSafeAsync("ThermoKetoBridge.setLocalSetting", key, value);

    public virtual Task ObserveLoadMoreAsync<T>(ElementReference element, DotNetObjectReference<T> dotNetRef) where T : class =>
        InvokeVoidSafeAsync("ThermoKetoBridge.observeLoadMore", element, dotNetRef);

    public virtual Task UnobserveLoadMoreAsync() =>
        InvokeVoidSafeAsync("ThermoKetoBridge.unobserveLoadMore");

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
            // Ignorer proprement les blocages navigateur (audio, WakeLock, localStorage restreint).
        }
    }
}
