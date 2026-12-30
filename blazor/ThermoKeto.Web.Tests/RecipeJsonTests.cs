using System.Text.Json;
using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public class RecipeJsonTests
{
    private const string RealSampleJson = """
        [
          {
            "id": "mayonnaise-cetogene-a-l-huile-de-noisette",
            "title": "Mayonnaise cétogène à l'huile de noisette",
            "category": "Autres",
            "tags": ["Cétogène", "Sauce", "Notebook Keto"],
            "source": "50 Nuances de gras",
            "isKeto": true,
            "isVaroma": false,
            "illustration": "beurre",
            "servings": 5,
            "prepTimeMin": 10,
            "cookTimeMin": 0,
            "restTimeMin": 30,
            "difficulty": "Facile",
            "nutrition": {
              "calories": 196,
              "netCarbsG": 0.1,
              "fatG": 21.3,
              "proteinG": 0.8
            },
            "ingredients": [
              { "section": "Principal", "name": "Jaune d'œuf", "qty": 1, "unit": "pièce" },
              { "section": "Principal", "name": "Moutarde", "qty": 20, "unit": "g" }
            ],
            "steps": [
              { "instruction": "Mettre les ingrédients dans le bol.", "timeSec": 60, "temp": "", "speed": "4", "reverse": false }
            ]
          }
        ]
        """;

    [Fact]
    public void DeserializeAndSerialize_PreservesExact16Keys_FromRealSample()
    {
        var result = RecipeJsonExchangeService.DeserializeRecipes(RealSampleJson);

        Assert.Null(result.Error);
        var recipe = Assert.Single(result.Recipes);
        Assert.Equal("mayonnaise-cetogene-a-l-huile-de-noisette", recipe.Id);
        Assert.Equal("Autres", recipe.Category);
        Assert.True(recipe.IsKeto);
        Assert.Equal(0.1, recipe.Nutrition.NetCarbsG);
        Assert.Equal(2, recipe.Ingredients.Count);
        Assert.Single(recipe.Steps);

        var reserialized = RecipeJsonExchangeService.SerializeRecipes(result.Recipes);
        using var doc = JsonDocument.Parse(reserialized);
        var item = doc.RootElement[0];

        var keys = item.EnumerateObject().Select(p => p.Name).OrderBy(k => k).ToArray();
        var expectedKeys = new[]
        {
            "category", "cookTimeMin", "difficulty", "id", "illustration",
            "ingredients", "isKeto", "isVaroma", "nutrition", "prepTimeMin",
            "restTimeMin", "servings", "source", "steps", "tags", "title"
        };

        Assert.Equal(expectedKeys, keys);
    }

    [Fact]
    public void DeserializeRecipes_NormalizesMissingOptionalCollectionsAndNutrition()
    {
        const string partialJson = """
            [
              {
                "id": "soupe-rapide",
                "title": "Soupe rapide",
                "category": "Soupes & Potages"
              }
            ]
            """;

        var result = RecipeJsonExchangeService.DeserializeRecipes(partialJson);

        Assert.Null(result.Error);
        var recipe = Assert.Single(result.Recipes);
        Assert.NotNull(recipe.Tags);
        Assert.NotNull(recipe.Ingredients);
        Assert.NotNull(recipe.Steps);
        Assert.NotNull(recipe.Nutrition);
        Assert.Equal("plat", recipe.Illustration);
        Assert.Equal("Facile", recipe.Difficulty);
        Assert.Equal(4, recipe.Servings);
    }

    [Fact]
    public void DeserializeRecipes_ReturnsFrenchError_OnMalformedJson()
    {
        var result = RecipeJsonExchangeService.DeserializeRecipes("{ invalid json");

        Assert.NotNull(result.Error);
        Assert.Empty(result.Recipes);
    }

    [Theory]
    [InlineData("Crème brûlée à l'huile d'olive!", "creme-brulee-a-l-huile-d-olive")]
    [InlineData("   Bœuf Bourguignon — TM6  ", "boeuf-bourguignon-tm6")]
    public void GenerateSlug_RemovesAccentsAndNormalizes(string title, string expected)
    {
        Assert.Equal(expected, RecipeJsonExchangeService.GenerateSlug(title));
    }
}
