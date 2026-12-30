using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public class RecipeFilterServiceTests
{
    private static List<Recipe> SampleRecipes() =>
    [
        new()
        {
            Id = "veloute-brocoli",
            Title = "Velouté de brocoli crémeux",
            Category = RecipeCategories.SoupesEtPotages,
            Tags = ["Cétogène", "Rapide"],
            Source = "Livre Keto",
            IsKeto = true,
            IsVaroma = false,
            PrepTimeMin = 5,
            CookTimeMin = 15,
            Nutrition = new NutritionInfo { Calories = 240, NetCarbsG = 4.5 },
            Ingredients = [new Ingredient { Name = "Brocoli", Qty = 500, Unit = "g" }]
        },
        new()
        {
            Id = "saumon-varoma",
            Title = "Saumon vapeur au citron",
            Category = RecipeCategories.PoissonsEtVaroma,
            Tags = ["Varoma", "Cétogène"],
            Source = "TMX France",
            IsKeto = true,
            IsVaroma = true,
            PrepTimeMin = 10,
            CookTimeMin = 20,
            Nutrition = new NutritionInfo { Calories = 380, NetCarbsG = 2.0 },
            Ingredients = [new Ingredient { Name = "Pavé de saumon", Qty = 4, Unit = "pièces" }]
        },
        new()
        {
            Id = "fondant-chocolat",
            Title = "Fondant au chocolat classique",
            Category = RecipeCategories.GateauxEtDesserts,
            Tags = ["Dessert"],
            Source = "TMX France",
            IsKeto = false,
            IsVaroma = false,
            PrepTimeMin = 10,
            CookTimeMin = 25,
            Nutrition = new NutritionInfo { Calories = 450, NetCarbsG = 32.0 },
            Ingredients = [new Ingredient { Name = "Chocolat noir", Qty = 200, Unit = "g" }]
        }
    ];

    [Fact]
    public void Apply_SearchIsAccentAndCaseInsensitive_AcrossTitleAndIngredients()
    {
        var recipes = SampleRecipes();
        var filter = new RecipeFilter { SearchQuery = "veloute" };

        var result = RecipeFilterService.Apply(recipes, filter, new HashSet<string>(), new HashSet<string>());

        Assert.Single(result);
        Assert.Equal("veloute-brocoli", result[0].Id);

        filter.SearchQuery = "pave de saumon";
        var byIngredient = RecipeFilterService.Apply(recipes, filter, new HashSet<string>(), new HashSet<string>());
        Assert.Single(byIngredient);
        Assert.Equal("saumon-varoma", byIngredient[0].Id);
    }

    [Fact]
    public void Apply_CombinesCategoryKetoVaromaPhotoFavoritesCarbsAndSource()
    {
        var recipes = SampleRecipes();
        var photos = new HashSet<string> { "saumon-varoma", "fondant-chocolat" };
        var favorites = new HashSet<string> { "saumon-varoma" };
        var filter = new RecipeFilter
        {
            Category = RecipeCategories.PoissonsEtVaroma,
            KetoOnly = true,
            VaromaOnly = true,
            WithPhotoOnly = true,
            FavoritesOnly = true,
            MaxNetCarbsG = 5.0,
            SourceBook = "TMX France"
        };

        var result = RecipeFilterService.Apply(recipes, filter, photos, favorites);

        Assert.Single(result);
        Assert.Equal("saumon-varoma", result[0].Id);
    }

    [Fact]
    public void Apply_SortsByTitleTimeAndNetCarbs()
    {
        var recipes = SampleRecipes();

        var byTitle = RecipeFilterService.Apply(recipes, new RecipeFilter { SortBy = RecipeSortOption.TitleAsc }, new HashSet<string>(), new HashSet<string>());
        Assert.Equal(["fondant-chocolat", "saumon-varoma", "veloute-brocoli"], byTitle.Select(r => r.Id));

        var byTime = RecipeFilterService.Apply(recipes, new RecipeFilter { SortBy = RecipeSortOption.TotalTimeAsc }, new HashSet<string>(), new HashSet<string>());
        Assert.Equal(["veloute-brocoli", "saumon-varoma", "fondant-chocolat"], byTime.Select(r => r.Id));

        var byCarbs = RecipeFilterService.Apply(recipes, new RecipeFilter { SortBy = RecipeSortOption.NetCarbsAsc }, new HashSet<string>(), new HashSet<string>());
        Assert.Equal(["saumon-varoma", "veloute-brocoli", "fondant-chocolat"], byCarbs.Select(r => r.Id));
    }

    [Fact]
    public void CountByCategory_AndGetDistinctSources_ReturnAccurateAggregates()
    {
        var recipes = SampleRecipes();

        var counts = RecipeFilterService.CountByCategory(recipes);
        Assert.Equal(1, counts[RecipeCategories.SoupesEtPotages]);
        Assert.Equal(1, counts[RecipeCategories.PoissonsEtVaroma]);
        Assert.Equal(1, counts[RecipeCategories.GateauxEtDesserts]);
        Assert.Equal(0, counts[RecipeCategories.PlatsCetogenes]);

        var sources = RecipeFilterService.GetDistinctSources(recipes);
        Assert.Equal(["Livre Keto", "TMX France"], sources);
    }
}
