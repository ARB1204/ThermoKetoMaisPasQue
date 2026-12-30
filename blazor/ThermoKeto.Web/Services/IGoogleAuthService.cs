namespace ThermoKeto.Web.Services;

/// <summary>
/// Contrat d'authentification Google Drive.
/// Isolé pour pouvoir passer de l'Approche A (OAuth navigateur pur) à l'Approche B (Cloudflare Worker) sans modifier le reste.
/// </summary>
public interface IGoogleAuthService
{
    bool IsConfigured { get; }
    bool IsSignedIn { get; }
    event Action? OnAuthStateChanged;

    Task InitializeAsync();
    Task<string?> GetClientIdAsync();
    Task SetClientIdAsync(string clientId);
    Task<string?> GetAccessTokenAsync(bool interactive);
    Task InvalidateTokenAsync();
    Task SignOutAsync();
}
