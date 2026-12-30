using System.Globalization;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.RegularExpressions;
using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

public sealed record RecipeImportResult(IReadOnlyList<Recipe> Recipes, string? Error);

/// <summary>
/// Import, export et normalisation JSON stricts compatibles avec thermoketo_recipes.json (16 clés exactes).
/// </summary>
public static partial class RecipeJsonExchangeService
{
    public static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    public static RecipeImportResult DeserializeRecipes(string json)
    {
        if (string.IsNullOrWhiteSpace(json))
        {
            return new RecipeImportResult([], "Le fichier JSON est vide.");
        }

        try
        {
            var raw = JsonSerializer.Deserialize<List<Recipe>>(json, JsonOptions);
            if (raw is null)
            {
                return new RecipeImportResult([], "Le fichier JSON ne contient pas une liste de recettes valide.");
            }

            var normalized = new List<Recipe>(raw.Count);
            var seenIds = new HashSet<string>(StringComparer.Ordinal);

            foreach (var recipe in raw)
            {
                if (recipe is null)
                {
                    continue;
                }

                var clean = Normalize(recipe);
                if (string.IsNullOrWhiteSpace(clean.Title))
                {
                    continue;
                }

                if (string.IsNullOrWhiteSpace(clean.Id))
                {
                    clean.Id = GenerateSlug(clean.Title);
                }

                if (seenIds.Add(clean.Id))
                {
                    normalized.Add(clean);
                }
            }

            return new RecipeImportResult(normalized, null);
        }
        catch (JsonException ex)
        {
            return new RecipeImportResult([], $"JSON invalide : {ex.Message}");
        }
    }

    public static string SerializeRecipes(IEnumerable<Recipe> recipes)
    {
        var normalized = recipes.Select(Normalize).ToList();
        return JsonSerializer.Serialize(normalized, JsonOptions);
    }

    public static Recipe Normalize(Recipe recipe)
    {
        var category = RecipeCategories.All.Contains(recipe.Category)
            ? recipe.Category
            : RecipeCategories.Autres;

        var illustration = RecipeCategories.Illustrations.Contains(recipe.Illustration)
            ? recipe.Illustration
            : RecipeCategories.DefaultIllustration;

        var difficulty = RecipeCategories.Difficulties.Contains(recipe.Difficulty)
            ? recipe.Difficulty
            : RecipeCategories.DefaultDifficulty;

        return new Recipe
        {
            Id = (recipe.Id ?? string.Empty).Trim(),
            Title = (recipe.Title ?? string.Empty).Trim(),
            Category = category,
            Tags = (recipe.Tags ?? []).Where(t => !string.IsNullOrWhiteSpace(t)).Select(t => t.Trim()).ToList(),
            Source = (recipe.Source ?? string.Empty).Trim(),
            IsKeto = recipe.IsKeto,
            IsVaroma = recipe.IsVaroma,
            Illustration = illustration,
            Servings = recipe.Servings > 0 ? recipe.Servings : 4,
            PrepTimeMin = Math.Max(0, recipe.PrepTimeMin),
            CookTimeMin = Math.Max(0, recipe.CookTimeMin),
            RestTimeMin = Math.Max(0, recipe.RestTimeMin),
            Difficulty = difficulty,
            Nutrition = recipe.Nutrition is null
                ? new NutritionInfo()
                : new NutritionInfo
                {
                    Calories = Math.Max(0, recipe.Nutrition.Calories),
                    NetCarbsG = Math.Max(0, recipe.Nutrition.NetCarbsG),
                    FatG = Math.Max(0, recipe.Nutrition.FatG),
                    ProteinG = Math.Max(0, recipe.Nutrition.ProteinG)
                },
            Ingredients = (recipe.Ingredients ?? []).Where(i => i is not null).Select(i => new Ingredient
            {
                Section = string.IsNullOrWhiteSpace(i.Section) ? "Principal" : i.Section.Trim(),
                Name = (i.Name ?? string.Empty).Trim(),
                Qty = Math.Max(0, i.Qty),
                Unit = (i.Unit ?? string.Empty).Trim()
            }).ToList(),
            Steps = (recipe.Steps ?? []).Where(s => s is not null).Select(s => new RecipeStep
            {
                Instruction = (s.Instruction ?? string.Empty).Trim(),
                TimeSec = Math.Max(0, s.TimeSec),
                Temp = (s.Temp ?? string.Empty).Trim(),
                Speed = (s.Speed ?? string.Empty).Trim(),
                Reverse = s.Reverse
            }).ToList()
        };
    }

    public static string GenerateSlug(string title)
    {
        if (string.IsNullOrWhiteSpace(title))
        {
            return "recette";
        }

        var expanded = title
            .Trim()
            .ToLowerInvariant()
            .Replace("œ", "oe")
            .Replace("æ", "ae");

        var formD = expanded.Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(formD.Length);
        foreach (var ch in formD)
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark)
            {
                sb.Append(ch);
            }
        }

        var ascii = NonAlnumRegex().Replace(sb.ToString(), "-").Trim('-');
        return string.IsNullOrEmpty(ascii) ? "recette" : ascii;
    }

    [GeneratedRegex("[^a-z0-9]+", RegexOptions.Compiled)]
    private static partial Regex NonAlnumRegex();
}
