using Bunit;
using Microsoft.Extensions.DependencyInjection;
using Radzen;
using ThermoKeto.Web.Components;
using ThermoKeto.Web.Models;
using ThermoKeto.Web.Pages;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public sealed class InteractivePagesTests : BunitContext
{
    private readonly FakeRecipeRepository _repo = new();
    private readonly RecipeStateService _state;
    private readonly FakeGoogleAuthService _auth = new();
    private readonly FakeGoogleDriveClient _drive = new();

    public InteractivePagesTests()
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
    public async Task RecipeDetail_ScalesServingsAndAddsScaledIngredientsToShoppingList()
    {
        _repo.BaseRecipes =
        [
            new Recipe
            {
                Id = "veloute-brocoli",
                Title = "Velouté de brocoli",
                Category = RecipeCategories.SoupesEtPotages,
                Servings = 4,
                PrepTimeMin = 5,
                CookTimeMin = 15,
                Ingredients = [new Ingredient { Section = "Principal", Name = "Brocoli", Qty = 400, Unit = "g" }],
                Steps = [new RecipeStep { Instruction = "Cuire.", TimeSec = 900, Temp = "100°C", Speed = "1" }]
            }
        ];
        await _state.InitializeAsync();

        var cut = Render<RecipeDetail>(p => p.Add(x => x.Id, "veloute-brocoli"));

        Assert.Contains("400", cut.Markup);
        await cut.InvokeAsync(() => cut.Find("[data-testid='servings-plus']").Click());
        Assert.Contains("500", cut.Markup);

        await cut.InvokeAsync(() => cut.Find("[data-testid='add-shopping']").Click());
        var item = Assert.Single(_state.ShoppingItems);
        Assert.Equal("Brocoli", item.Name);
        Assert.Equal(500, item.Qty);
    }

    [Fact]
    public async Task RecipeEditorDialog_ValidatesRequiredTitleAndEmitsRecipeOnValidSubmit()
    {
        await _state.InitializeAsync();
        RecipeEditorResult? saved = null;

        var cut = Render<RecipeEditorDialog>(p => p
            .Add(x => x.InitialRecipe, new Recipe { Title = "", Category = RecipeCategories.PlatsCetogenes })
            .Add(x => x.OnSaved, res => saved = res));

        // Submitting with empty title must show validation message and not invoke OnSaved
        await cut.InvokeAsync(() => cut.Find("form").Submit());
        Assert.Null(saved);
        Assert.Contains("Le titre est obligatoire.", cut.Markup);

        // Provide title and submit
        cut.Find("[data-testid='editor-title'] input").Change("Gratin de courgettes keto");
        await cut.InvokeAsync(() => cut.Find("form").Submit());

        Assert.NotNull(saved);
        Assert.Equal("Gratin de courgettes keto", saved!.Recipe.Title);
    }

    [Fact]
    public async Task ShoppingList_AddsManualItemTogglesAndClearsChecked()
    {
        await _state.InitializeAsync();
        var cut = Render<ShoppingList>();

        cut.Find("[data-testid='shop-name'] input").Change("Crème fraîche");
        await cut.InvokeAsync(() => cut.Find("[data-testid='shop-add']").Click());

        var item = Assert.Single(_state.ShoppingItems);
        Assert.Equal("Crème fraîche", item.Name);
        Assert.Contains("Crème fraîche", cut.Markup);

        await _state.ToggleShoppingItemAsync(item.Id);
        cut.Render();
        Assert.True(_state.ShoppingItems[0].IsChecked);

        await cut.InvokeAsync(() => cut.Find("[data-testid='shop-clear-checked']").Click());
        Assert.Empty(_state.ShoppingItems);
    }

    [Fact]
    public async Task Settings_PersistsGoogleClientIdAndShowsJsonControls()
    {
        await _state.InitializeAsync();
        var cut = Render<Settings>();

        Assert.Contains("Google Drive", cut.Markup);
        Assert.Contains("Exporter en JSON", cut.Markup);
        Assert.Contains("Télécharger toutes les photos", cut.Markup);
        Assert.DoesNotContain("Apparence", cut.Markup);

        cut.Find("[data-testid='google-client-id'] input").Change("123456-test.apps.googleusercontent.com");
        await cut.InvokeAsync(() => cut.Find("[data-testid='save-client-id']").Click());

        Assert.Equal("123456-test.apps.googleusercontent.com", await _auth.GetClientIdAsync());
    }
}
