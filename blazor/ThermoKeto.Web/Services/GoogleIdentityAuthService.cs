namespace ThermoKeto.Web.Services;

/// <summary>
/// Implémentation Approche A : Google Identity Services (popup desktop) + redirection OAuth 2.0 (iOS PWA standalone).
/// </summary>
public sealed class GoogleIdentityAuthService(BrowserBridgeService bridge) : IGoogleAuthService
{
    public const string DriveFileScope = "https://www.googleapis.com/auth/drive.file";
    private const string ClientIdStorageKey = "tk_google_client_id";

    private string? _clientId;
    private string? _accessToken;
    private DateTimeOffset _expiresAtUtc = DateTimeOffset.MinValue;
    private bool _initialized;

    public bool IsConfigured => !string.IsNullOrWhiteSpace(_clientId);
    public bool IsSignedIn => !string.IsNullOrWhiteSpace(_accessToken) && DateTimeOffset.UtcNow < _expiresAtUtc;
    public event Action? OnAuthStateChanged;

    public static string NormalizeClientId(string? clientId)
    {
        if (string.IsNullOrEmpty(clientId))
        {
            return string.Empty;
        }

        var buffer = new char[clientId.Length];
        var len = 0;
        foreach (var ch in clientId)
        {
            if (char.IsWhiteSpace(ch) || ch is '\u200B' or '\u200C' or '\u200D' or '\uFEFF')
            {
                continue;
            }

            buffer[len++] = ch;
        }

        return new string(buffer, 0, len);
    }

    public async Task InitializeAsync()
    {
        if (_initialized)
        {
            return;
        }

        _clientId = NormalizeClientId(await bridge.GetLocalSettingAsync(ClientIdStorageKey));

        // Capture un éventuel jeton revenu via redirection OAuth (iOS PWA standalone)
        var redirectToken = await bridge.ConsumeRedirectTokenAsync();
        if (redirectToken is not null && !string.IsNullOrWhiteSpace(redirectToken.AccessToken))
        {
            SetToken(redirectToken.AccessToken, redirectToken.ExpiresInSec);
        }

        _initialized = true;
        OnAuthStateChanged?.Invoke();
    }

    public async Task<string?> GetClientIdAsync()
    {
        await InitializeAsync();
        return _clientId;
    }

    public async Task SetClientIdAsync(string clientId)
    {
        _clientId = NormalizeClientId(clientId);
        await bridge.SetLocalSettingAsync(ClientIdStorageKey, _clientId);
        await InvalidateTokenAsync();
    }

    public async Task<string?> GetAccessTokenAsync(bool interactive)
    {
        await InitializeAsync();

        if (!IsConfigured)
        {
            return null;
        }

        if (IsSignedIn)
        {
            return _accessToken;
        }

        if (!interactive)
        {
            return null;
        }

        var result = await bridge.StartGoogleAuthAsync(_clientId!, DriveFileScope, interactive: true);
        if (result.Redirected)
        {
            return null;
        }

        if (!string.IsNullOrWhiteSpace(result.AccessToken))
        {
            SetToken(result.AccessToken, result.ExpiresInSec);
            OnAuthStateChanged?.Invoke();
            return _accessToken;
        }

        return null;
    }

    public Task InvalidateTokenAsync()
    {
        _accessToken = null;
        _expiresAtUtc = DateTimeOffset.MinValue;
        OnAuthStateChanged?.Invoke();
        return Task.CompletedTask;
    }

    public Task SignOutAsync() => InvalidateTokenAsync();

    private void SetToken(string token, int expiresInSec)
    {
        _accessToken = token;
        var safeDuration = Math.Max(60, (expiresInSec > 0 ? expiresInSec : 3500) - 60);
        _expiresAtUtc = DateTimeOffset.UtcNow.AddSeconds(safeDuration);
    }
}
