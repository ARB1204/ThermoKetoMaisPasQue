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

    [Fact]
    public async Task Settings_EnablesConnectButtonAfterIosPasteWithoutBlur()
    {
        _auth.ClientId = null;
        _auth.Token = null;
        await _state.InitializeAsync();
        var cut = Render<Settings>();

        var connectBtn = cut.FindAll("button").First(b => b.TextContent.Contains("Connecter & Synchroniser"));
        Assert.True(connectBtn.HasAttribute("disabled"), "Le bouton doit être désactivé tant qu'aucun Client ID n'est saisi.");

        // Sur iOS Safari / PWA standalone, coller dans un <input> puis toucher <button> "Enregistrer"
        // déclenche "input" sans jamais déclencher "blur"/"change" avant le clic.
        cut.Find("[data-testid='google-client-id'] input").Input(" 123456-ios.apps.googleusercontent.com \n");
        await cut.InvokeAsync(() => cut.Find("[data-testid='save-client-id']").Click());

        Assert.True(_auth.IsConfigured);
        Assert.Equal("123456-ios.apps.googleusercontent.com", await _auth.GetClientIdAsync());

        connectBtn = cut.FindAll("button").First(b => b.TextContent.Contains("Connecter & Synchroniser"));
        Assert.False(connectBtn.HasAttribute("disabled"), "Le bouton Connecter & Synchroniser doit être actif après enregistrement.");
    }

    [Fact]
    public async Task Settings_AutoSavesPastedClientIdWhenClickingConnectDirectly()
    {
        _auth.ClientId = null;
        _auth.Token = null;
        await _state.InitializeAsync();
        var cut = Render<Settings>();

        cut.Find("[data-testid='google-client-id'] input").Input("987654-direct.apps.googleusercontent.com");

        var connectBtn = cut.FindAll("button").First(b => b.TextContent.Contains("Connecter & Synchroniser"));
        Assert.False(connectBtn.HasAttribute("disabled"), "Le bouton doit s'activer dès la saisie d'un Client ID.");

        await cut.InvokeAsync(() => connectBtn.Click());

        Assert.True(_auth.IsConfigured);
        Assert.Equal("987654-direct.apps.googleusercontent.com", await _auth.GetClientIdAsync());
    }

    [Fact]
    public async Task GoogleIdentityAuthService_StripsWhitespaceAndNewlinesFromClientId()
    {
        var bridge = new InMemorySettingsBridge(JSInterop.JSRuntime);
        var auth = new GoogleIdentityAuthService(bridge);

        await auth.SetClientIdAsync("  123456-abc\r\n\t.apps.googleusercontent.com \u200B ");

        Assert.True(auth.IsConfigured);
        Assert.Equal("123456-abc.apps.googleusercontent.com", await auth.GetClientIdAsync());
        Assert.Equal("123456-abc.apps.googleusercontent.com", bridge.Settings["tk_google_client_id"]);
    }

    private sealed class InMemorySettingsBridge(Microsoft.JSInterop.IJSRuntime js) : BrowserBridgeService(js)
    {
        public Dictionary<string, string> Settings { get; } = new(StringComparer.Ordinal);

        public override Task<string?> GetLocalSettingAsync(string key) =>
            Task.FromResult(Settings.TryGetValue(key, out var val) ? val : null);

        public override Task SetLocalSettingAsync(string key, string value)
        {
            if (string.IsNullOrEmpty(value))
            {
                Settings.Remove(key);
            }
            else
            {
                Settings[key] = value;
            }
            return Task.CompletedTask;
        }
    }
}
