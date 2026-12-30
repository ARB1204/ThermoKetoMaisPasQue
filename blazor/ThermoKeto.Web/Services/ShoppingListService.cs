using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

/// <summary>
/// Construction des articles de liste de courses à partir d'une recette ou d'une saisie manuelle.
/// </summary>
public static class ShoppingListService
{
    public static IReadOnlyList<ShoppingItem> BuildItemsFromRecipe(
        Recipe recipe,
        int targetServings,
        DateTimeOffset nowUtc)
    {
        var items = new List<ShoppingItem>();
        foreach (var ingredient in recipe.Ingredients)
        {
            if (string.IsNullOrWhiteSpace(ingredient.Name))
            {
                continue;
            }

            var scaledQty = ServingsScaler.ScaleQuantity(ingredient.Qty, recipe.Servings, targetServings);
            items.Add(new ShoppingItem
            {
                Id = Guid.NewGuid().ToString("N"),
                Name = ingredient.Name.Trim(),
                Qty = Math.Round(scaledQty, 2, MidpointRounding.AwayFromZero),
                Unit = (ingredient.Unit ?? string.Empty).Trim(),
                RecipeId = recipe.Id,
                RecipeTitle = recipe.Title,
                IsChecked = false,
                UpdatedAtUtc = nowUtc,
                IsDeleted = false
            });
        }

        return items;
    }

    public static ShoppingItem CreateManualItem(string name, double qty, string unit, DateTimeOffset nowUtc) => new()
    {
        Id = Guid.NewGuid().ToString("N"),
        Name = (name ?? string.Empty).Trim(),
        Qty = Math.Max(0, qty),
        Unit = (unit ?? string.Empty).Trim(),
        RecipeId = null,
        RecipeTitle = null,
        IsChecked = false,
        UpdatedAtUtc = nowUtc,
        IsDeleted = false
    };
}
