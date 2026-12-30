using System.Text.Json.Serialization;

namespace ThermoKeto.Web.Models;

/// <summary>
/// Journal léger synchronisé sur Google Drive (recipes-changes.json) séparé de la base Mac.
/// Permet une fusion déterministe sans conflit entre Mac, iPhone et iPad.
/// </summary>
public sealed class RecipeChangeSet
{
    [JsonPropertyName("schemaVersion")]
    public int SchemaVersion { get; set; } = 1;

    [JsonPropertyName("upserts")]
    public Dictionary<string, RecipeUpsert> Upserts { get; set; } = new(StringComparer.Ordinal);

    [JsonPropertyName("deletes")]
    public Dictionary<string, DateTimeOffset> Deletes { get; set; } = new(StringComparer.Ordinal);

    [JsonPropertyName("favorites")]
    public Dictionary<string, FavoriteEntry> Favorites { get; set; } = new(StringComparer.Ordinal);

    [JsonPropertyName("userPhotos")]
    public Dictionary<string, UserPhotoEntry> UserPhotos { get; set; } = new(StringComparer.Ordinal);

    [JsonPropertyName("shoppingItems")]
    public Dictionary<string, ShoppingItem> ShoppingItems { get; set; } = new(StringComparer.Ordinal);

    /// <summary>
    /// Flag purement local (non sérialisé dans recipes-changes.json sur Drive) indiquant qu'un push est en attente.
    /// </summary>
    [JsonIgnore]
    public bool HasPendingPush { get; set; }
}

public sealed class RecipeUpsert
{
    [JsonPropertyName("updatedAtUtc")]
    public DateTimeOffset UpdatedAtUtc { get; set; }

    [JsonPropertyName("recipe")]
    public Recipe Recipe { get; set; } = new();
}

public sealed class FavoriteEntry
{
    [JsonPropertyName("isFavorite")]
    public bool IsFavorite { get; set; }

    [JsonPropertyName("updatedAtUtc")]
    public DateTimeOffset UpdatedAtUtc { get; set; }
}
