using System.ComponentModel.DataAnnotations;
using System.Text.Json.Serialization;

namespace ThermoKeto.Web.Models;

/// <summary>
/// Recette ThermoKeto conforme au schéma JSON strict à 16 clés de thermoketo_recipes.json.
/// </summary>
public sealed class Recipe
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [Required(ErrorMessage = "Le titre est obligatoire.")]
    [JsonPropertyName("title")]
    public string Title { get; set; } = string.Empty;

    [Required(ErrorMessage = "La catégorie est obligatoire.")]
    [JsonPropertyName("category")]
    public string Category { get; set; } = RecipeCategories.PlatsCetogenes;

    [JsonPropertyName("tags")]
    public List<string> Tags { get; set; } = [];

    [JsonPropertyName("source")]
    public string Source { get; set; } = string.Empty;

    [JsonPropertyName("isKeto")]
    public bool IsKeto { get; set; } = true;

    [JsonPropertyName("isVaroma")]
    public bool IsVaroma { get; set; }

    [JsonPropertyName("illustration")]
    public string Illustration { get; set; } = RecipeCategories.DefaultIllustration;

    [Range(1, 50, ErrorMessage = "Le nombre de portions doit être compris entre 1 et 50.")]
    [JsonPropertyName("servings")]
    public int Servings { get; set; } = 4;

    [Range(0, 1440)]
    [JsonPropertyName("prepTimeMin")]
    public int PrepTimeMin { get; set; }

    [Range(0, 1440)]
    [JsonPropertyName("cookTimeMin")]
    public int CookTimeMin { get; set; }

    [Range(0, 2880)]
    [JsonPropertyName("restTimeMin")]
    public int RestTimeMin { get; set; }

    [JsonPropertyName("difficulty")]
    public string Difficulty { get; set; } = RecipeCategories.DefaultDifficulty;

    [JsonPropertyName("nutrition")]
    public NutritionInfo Nutrition { get; set; } = new();

    [JsonPropertyName("ingredients")]
    public List<Ingredient> Ingredients { get; set; } = [];

    [JsonPropertyName("steps")]
    public List<RecipeStep> Steps { get; set; } = [];

    [JsonIgnore]
    public int TotalTimeMin => PrepTimeMin + CookTimeMin + RestTimeMin;

    public Recipe DeepClone() => new()
    {
        Id = Id,
        Title = Title,
        Category = Category,
        Tags = [.. Tags],
        Source = Source,
        IsKeto = IsKeto,
        IsVaroma = IsVaroma,
        Illustration = Illustration,
        Servings = Servings,
        PrepTimeMin = PrepTimeMin,
        CookTimeMin = CookTimeMin,
        RestTimeMin = RestTimeMin,
        Difficulty = Difficulty,
        Nutrition = new NutritionInfo
        {
            Calories = Nutrition.Calories,
            NetCarbsG = Nutrition.NetCarbsG,
            FatG = Nutrition.FatG,
            ProteinG = Nutrition.ProteinG
        },
        Ingredients = Ingredients.Select(i => new Ingredient
        {
            Section = i.Section,
            Name = i.Name,
            Qty = i.Qty,
            Unit = i.Unit
        }).ToList(),
        Steps = Steps.Select(s => new RecipeStep
        {
            Instruction = s.Instruction,
            TimeSec = s.TimeSec,
            Temp = s.Temp,
            Speed = s.Speed,
            Reverse = s.Reverse
        }).ToList()
    };
}

public sealed class NutritionInfo
{
    [JsonPropertyName("calories")]
    public double Calories { get; set; }

    [JsonPropertyName("netCarbsG")]
    public double NetCarbsG { get; set; }

    [JsonPropertyName("fatG")]
    public double FatG { get; set; }

    [JsonPropertyName("proteinG")]
    public double ProteinG { get; set; }
}

public sealed class Ingredient
{
    [JsonPropertyName("section")]
    public string Section { get; set; } = "Principal";

    [JsonPropertyName("name")]
    public string Name { get; set; } = string.Empty;

    [JsonPropertyName("qty")]
    public double Qty { get; set; }

    [JsonPropertyName("unit")]
    public string Unit { get; set; } = string.Empty;
}

public sealed class RecipeStep
{
    [JsonPropertyName("instruction")]
    public string Instruction { get; set; } = string.Empty;

    [JsonPropertyName("timeSec")]
    public int TimeSec { get; set; }

    [JsonPropertyName("temp")]
    public string Temp { get; set; } = string.Empty;

    [JsonPropertyName("speed")]
    public string Speed { get; set; } = string.Empty;

    [JsonPropertyName("reverse")]
    public bool Reverse { get; set; }
}
