using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public class ShoppingListServiceTests
{
    [Fact]
    public void BuildItemsFromRecipe_ScalesIngredientsAndLinksRecipeMetadata()
    {
        var now = new DateTimeOffset(2026, 12, 30, 9, 0, 0, TimeSpan.Zero);
        var recipe = new Recipe
        {
            Id = "veloute-brocoli",
            Title = "Velouté de brocoli",
            Servings = 4,
            Ingredients =
            [
                new Ingredient { Name = "Brocoli", Qty = 400, Unit = "g" },
                new Ingredient { Name = "Sel", Qty = 0, Unit = "QS" },
                new Ingredient { Name = "   ", Qty = 10, Unit = "g" }
            ]
        };

        var items = ShoppingListService.BuildItemsFromRecipe(recipe, targetServings: 2, now);

        Assert.Equal(2, items.Count);
        Assert.Equal("Brocoli", items[0].Name);
        Assert.Equal(200, items[0].Qty);
        Assert.Equal("g", items[0].Unit);
        Assert.Equal("veloute-brocoli", items[0].RecipeId);
        Assert.Equal("Velouté de brocoli", items[0].RecipeTitle);
        Assert.Equal(now, items[0].UpdatedAtUtc);
        Assert.False(items[0].IsChecked);
        Assert.Equal(0, items[1].Qty);
    }

    [Fact]
    public void CreateManualItem_TrimsValuesAndGeneratesUniqueId()
    {
        var now = new DateTimeOffset(2026, 12, 30, 9, 5, 0, TimeSpan.Zero);

        var item = ShoppingListService.CreateManualItem("  Crème fraîche  ", 250, " ml ", now);

        Assert.False(string.IsNullOrWhiteSpace(item.Id));
        Assert.Equal("Crème fraîche", item.Name);
        Assert.Equal(250, item.Qty);
        Assert.Equal("ml", item.Unit);
        Assert.Null(item.RecipeId);
        Assert.Equal(now, item.UpdatedAtUtc);
    }
}
