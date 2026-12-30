using Bunit;
using Microsoft.Extensions.DependencyInjection;
using Radzen;
using ThermoKeto.Web.Components;
using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public sealed class DishIllustrationAndFilterCountsTests : BunitContext
{
    public DishIllustrationAndFilterCountsTests()
    {
        JSInterop.Mode = JSRuntimeMode.Loose;
        Services.AddRadzenComponents();
    }

    [Theory]
    [InlineData("Agneau au couscous", RecipeCategories.PoissonsEtVaroma, "viande")]
    [InlineData("Poulet au curry", RecipeCategories.PlatsCetogenes, "volaille")]
    [InlineData("Filet mignon de porc", RecipeCategories.PlatsCetogenes, "porc")]
    [InlineData("Crevettes à l'ail", RecipeCategories.PoissonsEtVaroma, "crevettes")]
    [InlineData("Saumon vapeur", RecipeCategories.PoissonsEtVaroma, "poisson")]
    [InlineData("Velouté de brocoli", RecipeCategories.SoupesEtPotages, "soupe")]
    [InlineData("Fondant au chocolat", RecipeCategories.GateauxEtDesserts, "chocolat")]
    [InlineData("Tiramisu léger", RecipeCategories.GateauxEtDesserts, "millefeuille")]
    [InlineData("Pain keto aux graines", RecipeCategories.PainsEtPates, "pain")]
    [InlineData("Mayonnaise à l'huile de noisette", RecipeCategories.Autres, "beurre")]
    [InlineData("Burger cétogène", RecipeCategories.PlatsCetogenes, "burger")]
    [InlineData("Pizza chou-fleur", RecipeCategories.PlatsCetogenes, "pizza")]
    [InlineData("Salade avocat", RecipeCategories.PlatsCetogenes, "salade")]
    [InlineData("Omelette aux herbes", RecipeCategories.PlatsCetogenes, "oeufs")]
    [InlineData("Quiche au chèvre", RecipeCategories.PlatsCetogenes, "fromage")]
    [InlineData("Gratin de courgettes", RecipeCategories.PlatsCetogenes, "legumes")]
    [InlineData("Smoothie framboise", RecipeCategories.Autres, "boisson")]
    public void ResolveKey_MapsDishSemanticallyAndNeverAssignsFishToMeat(string title, string category, string expected)
    {
        var recipe = new Recipe { Title = title, Category = category };
        Assert.Equal(expected, DishIllustrationResolver.ResolveKey(recipe));
    }

    [Fact]
    public void ComputeCounts_ReturnsAccurateCountsForAllFiltersCategoriesAndSources()
    {
        var recipes = new List<Recipe>
        {
            new() { Id = "r1", Title = "Soupe", Category = RecipeCategories.SoupesEtPotages, IsKeto = true, IsVaroma = false, Source = "Livre A" },
            new() { Id = "r2", Title = "Saumon", Category = RecipeCategories.PoissonsEtVaroma, IsKeto = true, IsVaroma = true, Source = "Livre B" },
            new() { Id = "r3", Title = "Gâteau", Category = RecipeCategories.GateauxEtDesserts, IsKeto = false, IsVaroma = false, Source = "Livre A" }
        };

        var counts = RecipeFilterService.ComputeCounts(
            recipes,
            photoIds: new HashSet<string> { "r1", "r2" },
            favoriteIds: new HashSet<string> { "r2" });

        Assert.Equal(3, counts.Total);
        Assert.Equal(2, counts.Keto);
        Assert.Equal(1, counts.Varoma);
        Assert.Equal(2, counts.WithPhoto);
        Assert.Equal(1, counts.Favorites);
        Assert.Equal(2, counts.BySource["Livre A"]);
        Assert.Equal(1, counts.BySource["Livre B"]);
    }

    [Fact]
    public void DishIllustration_RendersEditorialSvgMatchingResolvedDish()
    {
        var meat = Render<DishIllustration>(p => p.Add(x => x.Recipe, new Recipe { Title = "Agneau rôti", Category = RecipeCategories.PlatsCetogenes }));
        Assert.Contains("#7D303A", meat.Markup);

        var fish = Render<DishIllustration>(p => p.Add(x => x.Recipe, new Recipe { Title = "Saumon vapeur", Category = RecipeCategories.PoissonsEtVaroma }));
        Assert.Contains("#3B82A8", fish.Markup);
    }

    [Fact]
    public void FilterSidebar_ShowsRecipeCountForEveryFilterToggle()
    {
        var counts = new RecipeFilterCounts(
            Total: 20,
            Keto: 14,
            Varoma: 6,
            WithPhoto: 9,
            Favorites: 3,
            ByCategory: RecipeCategories.All.ToDictionary(c => c, _ => 3),
            BySource: new Dictionary<string, int> { ["Livre Keto"] = 12, ["TMX France"] = 8 });

        var cut = Render<FilterSidebar>(p => p
            .Add(x => x.Filter, new RecipeFilter())
            .Add(x => x.Counts, counts));

        Assert.Contains("Cétogène (14)", cut.Markup);
        Assert.Contains("Varoma (6)", cut.Markup);
        Assert.Contains("Avec photo (9)", cut.Markup);
        Assert.Contains("Favoris (3)", cut.Markup);
        Assert.NotEmpty(cut.FindAll(".tk-source-dropdown"));
        var opts = cut.FindAll(".tk-source-option");
        Assert.NotEmpty(opts);
        Assert.Contains(opts, o => o.GetAttribute("title") == "Livre Keto (12)");
    }

    [Fact]
    public void GetBackgroundGradient_ReturnsDarkRichMultiStopGradient()
    {
        foreach (var key in new[] { "plat", "soupe", "poisson", "viande", "chocolat", "cake", "beurre" })
        {
            var bg = DishIllustrationResolver.GetBackgroundGradient(key);
            Assert.StartsWith("linear-gradient(145deg,", bg);
            Assert.Contains("100%", bg);
            Assert.DoesNotContain("0.16)", bg);
            Assert.DoesNotContain("0.18)", bg);
        }
    }
}
