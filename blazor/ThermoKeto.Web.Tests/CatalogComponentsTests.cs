using Bunit;
using Microsoft.Extensions.DependencyInjection;
using Radzen;
using ThermoKeto.Web.Components;
using ThermoKeto.Web.Layout;
using ThermoKeto.Web.Models;
using ThermoKeto.Web.Pages;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public sealed class CatalogComponentsTests : BunitContext
{
    private readonly FakeRecipeRepository _repo = new();
    private readonly RecipeStateService _state;
    private readonly FakeGoogleAuthService _auth = new();
    private readonly FakeGoogleDriveClient _drive = new();

    public CatalogComponentsTests()
    {
        JSInterop.Mode = JSRuntimeMode.Loose;
        Services.AddRadzenComponents();
        _state = new RecipeStateService(_repo);
        Services.AddSingleton<IRecipeRepository>(_repo);
        Services.AddSingleton(_state);
        Services.AddSingleton<IGoogleAuthService>(_auth);
        Services.AddSingleton<IGoogleDriveClient>(_drive);
        Services.AddSingleton<BrowserBridgeService>();
        Services.AddSingleton<GoogleDriveSyncService>();
        Services.AddSingleton<PhotoCacheService>();
    }

    [Fact]
    public async Task RecipePhotoBanner_RendersFullThumbSplitAndSvgFallback()
    {
        await _state.InitializeAsync();
        await _state.UpdatePhotoManifestAsync(new Dictionary<string, PhotoManifestEntry>
        {
            ["r-full"] = new() { File = "r-full.webp", Kind = "full", W = 600, H = 800, Sha1 = "s1" },
            ["r-thumb"] = new() { File = "r-thumb.webp", Kind = "thumb", W = 120, H = 90, Sha1 = "s2" }
        });
        await _repo.SavePhotoBlobAsync(new CachedPhotoRecord("book:r-full", "r-full", "book", "image/webp", "full", 600, 800, "s1", [1], false));
        await _repo.SavePhotoBlobAsync(new CachedPhotoRecord("book:r-thumb", "r-thumb", "book", "image/webp", "thumb", 120, 90, "s2", [2], false));

        var fullCut = Render<RecipePhotoBanner>(p => p
            .Add(x => x.Recipe, new Recipe { Id = "r-full", Title = "Full", Illustration = "plat" })
            .Add(x => x.Compact, true));
        Assert.NotEmpty(fullCut.FindAll(".tk-photo-full"));

        var thumbCut = Render<RecipePhotoBanner>(p => p
            .Add(x => x.Recipe, new Recipe { Id = "r-thumb", Title = "Thumb", Illustration = "soupe" })
            .Add(x => x.Compact, true));
        Assert.NotEmpty(thumbCut.FindAll(".tk-photo-thumb-split"));

        var svgCut = Render<RecipePhotoBanner>(p => p
            .Add(x => x.Recipe, new Recipe { Id = "r-none", Title = "Sans photo", Illustration = "poisson" })
            .Add(x => x.Compact, true));
        Assert.NotEmpty(svgCut.FindAll("svg.tk-dish-svg"));
    }

    [Fact]
    public async Task RecipeCard_RendersBadgesAndFiresOnOpen()
    {
        await _state.InitializeAsync();
        string? openedId = null;
        var recipe = new Recipe
        {
            Id = "saumon-varoma",
            Title = "Saumon vapeur",
            Category = RecipeCategories.PoissonsEtVaroma,
            IsKeto = true,
            IsVaroma = true,
            PrepTimeMin = 10,
            CookTimeMin = 20,
            Nutrition = new NutritionInfo { NetCarbsG = 2.5 }
        };

        var cut = Render<RecipeCard>(p => p
            .Add(x => x.Recipe, recipe)
            .Add(x => x.IsFavorite, false)
            .Add(x => x.OnOpen, id => openedId = id));

        Assert.Contains("Saumon vapeur", cut.Markup);
        Assert.Contains("Keto", cut.Markup);
        Assert.Contains("Varoma", cut.Markup);
        Assert.Contains("30 min", cut.Markup);

        await cut.InvokeAsync(() => cut.Find(".tk-recipe-card").Click());
        Assert.Equal("saumon-varoma", openedId);
    }

    [Fact]
    public void FilterSidebar_RendersAllSixCategoriesAndFilters()
    {
        var counts = RecipeCategories.All.ToDictionary(c => c, _ => 3);
        var cut = Render<FilterSidebar>(p => p
            .Add(x => x.Filter, new RecipeFilter())
            .Add(x => x.CategoryCounts, counts)
            .Add(x => x.Sources, ["Livre Keto", "TMX France"])
            .Add(x => x.TotalCount, 18)
            .Add(x => x.PhotoCount, 7));

        var buttonTexts = string.Join(" | ", cut.FindAll(".tk-cat-btn").Select(b => b.TextContent));
        foreach (var category in RecipeCategories.All)
        {
            Assert.Contains(category, buttonTexts);
        }

        Assert.Contains("Cétogène", cut.Markup);
        Assert.Contains("Varoma", cut.Markup);
        Assert.Contains("Avec photo", cut.Markup);
        Assert.Contains("Favoris", cut.Markup);
        Assert.Contains("Glucides nets max", cut.Markup);
        Assert.Contains("Livre source", cut.Markup);
    }

    [Fact]
    public async Task MainLayout_FooterMatchesExactRuleWithoutLicenseOrAuthor()
    {
        await _state.InitializeAsync();
        var cut = Render<MainLayout>();

        Assert.NotEmpty(cut.FindAll(".tk-header-bar .tk-header-actions"));
        Assert.Contains("ThermoKetoMaisPasQue", cut.Find(".tk-brand").TextContent);
        Assert.Contains("ThermoKetoMaisPasQue — 100 % local &amp; hors-ligne", cut.Markup);
        Assert.DoesNotContain("GPL", cut.Markup);
        Assert.DoesNotContain("Arnaud", cut.Markup);
    }

    [Fact]
    public async Task MainLayout_HeaderHasThemeToggleIconAndSwitchesLightDark()
    {
        JSInterop.Setup<bool>("ThermoKetoBridge.isDarkThemeActive").SetResult(false);
        await _state.InitializeAsync();

        var cut = Render<MainLayout>();
        var btn = cut.Find(".tk-header-actions [data-testid='theme-toggle']");
        Assert.Contains("dark_mode", btn.InnerHtml);

        await cut.InvokeAsync(() => btn.Click());

        var updatedBtn = cut.Find(".tk-header-actions [data-testid='theme-toggle']");
        Assert.Contains("light_mode", updatedBtn.InnerHtml);
        JSInterop.VerifyInvoke("ThermoKetoBridge.setTheme", calledTimes: 1);
    }

    [Fact]
    public async Task Home_UsesIncrementalLoadMoreWithoutPageButtons()
    {
        var many = Enumerable.Range(1, 60)
            .Select(i => new Recipe
            {
                Id = $"recette-{i:D3}",
                Title = $"Recette test {i:D3}",
                Category = RecipeCategories.PlatsCetogenes,
                IsKeto = true
            })
            .ToList();
        await _repo.SaveBaseRecipesAsync(many);
        await _state.InitializeAsync();

        var cut = Render<Home>();

        Assert.Equal(48, cut.FindAll(".tk-recipe-card").Count);
        Assert.DoesNotContain("Précédent", cut.Markup);
        Assert.DoesNotContain("Suivant", cut.Markup);
        Assert.Contains("Affichage de 48 sur 60 recettes", cut.Markup);
        Assert.Contains("Afficher 12 recettes de plus", cut.Markup);

        await cut.InvokeAsync(() => cut.Find(".tk-load-more-btn").Click());

        Assert.Equal(60, cut.FindAll(".tk-recipe-card").Count);
        Assert.Empty(cut.FindAll(".tk-load-more"));
    }
}
