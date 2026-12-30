using System.Text.Json.Serialization;

namespace ThermoKeto.Web.Models;

/// <summary>
/// Entrée du manifeste photos issu du pipeline Mac (photos-manifest.json).
/// </summary>
public sealed class PhotoManifestEntry
{
    [JsonPropertyName("file")]
    public string File { get; set; } = string.Empty;

    [JsonPropertyName("kind")]
    public string Kind { get; set; } = "full";

    [JsonPropertyName("w")]
    public int W { get; set; }

    [JsonPropertyName("h")]
    public int H { get; set; }

    [JsonPropertyName("sha1")]
    public string? Sha1 { get; set; }
}

/// <summary>
/// Métadonnées d'une photo ajoutée, remplacée ou masquée depuis la PWA (stockée dans user-photos/).
/// </summary>
public sealed class UserPhotoEntry
{
    [JsonPropertyName("fileName")]
    public string FileName { get; set; } = string.Empty;

    [JsonPropertyName("contentType")]
    public string ContentType { get; set; } = "image/webp";

    [JsonPropertyName("kind")]
    public string Kind { get; set; } = "full";

    [JsonPropertyName("w")]
    public int W { get; set; }

    [JsonPropertyName("h")]
    public int H { get; set; }

    [JsonPropertyName("sha1")]
    public string Sha1 { get; set; } = string.Empty;

    [JsonPropertyName("updatedAtUtc")]
    public DateTimeOffset UpdatedAtUtc { get; set; }

    [JsonPropertyName("isDeleted")]
    public bool IsDeleted { get; set; }
}
