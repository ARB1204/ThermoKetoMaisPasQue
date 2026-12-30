using System.Text.Json.Serialization;

namespace ThermoKeto.Web.Models;

/// <summary>
/// Article de la liste de courses, synchronisé via RecipeChangeSet sur Google Drive.
/// </summary>
public sealed class ShoppingItem
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [JsonPropertyName("name")]
    public string Name { get; set; } = string.Empty;

    [JsonPropertyName("qty")]
    public double Qty { get; set; }

    [JsonPropertyName("unit")]
    public string Unit { get; set; } = string.Empty;

    [JsonPropertyName("recipeId")]
    public string? RecipeId { get; set; }

    [JsonPropertyName("recipeTitle")]
    public string? RecipeTitle { get; set; }

    [JsonPropertyName("isChecked")]
    public bool IsChecked { get; set; }

    [JsonPropertyName("updatedAtUtc")]
    public DateTimeOffset UpdatedAtUtc { get; set; }

    [JsonPropertyName("isDeleted")]
    public bool IsDeleted { get; set; }

    public ShoppingItem Clone() => new()
    {
        Id = Id,
        Name = Name,
        Qty = Qty,
        Unit = Unit,
        RecipeId = RecipeId,
        RecipeTitle = RecipeTitle,
        IsChecked = IsChecked,
        UpdatedAtUtc = UpdatedAtUtc,
        IsDeleted = IsDeleted
    };
}
