using System.Globalization;
using System.Text;
using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

public sealed record RecipeFilterCounts(
    int Total,
    int Keto,
    int Varoma,
    int WithPhoto,
    int Favorites,
    IReadOnlyDictionary<string, int> ByCategory,
    IReadOnlyDictionary<string, int> BySource)
{
    public static RecipeFilterCounts Empty { get; } = new(
        0,
        0,
        0,
        0,
        0,
        RecipeCategories.All.ToDictionary(c => c, _ => 0, StringComparer.Ordinal),
        new Dictionary<string, int>(StringComparer.Ordinal));
}

/// <summary>
/// Filtrage, recherche insensible aux accents, compteurs par catégorie et tri des recettes en C# pur (LINQ).
/// </summary>
public static class RecipeFilterService
{
    public static RecipeFilterCounts ComputeCounts(
        IReadOnlyList<Recipe> recipes,
        IReadOnlySet<string> photoIds,
        IReadOnlySet<string> favoriteIds)
    {
        var byCategory = RecipeCategories.All.ToDictionary(c => c, _ => 0, StringComparer.Ordinal);
        var bySource = new Dictionary<string, int>(StringComparer.Ordinal);
        var keto = 0;
        var varoma = 0;
        var withPhoto = 0;
        var favorites = 0;

        foreach (var recipe in recipes)
        {
            if (recipe.IsKeto) keto++;
            if (recipe.IsVaroma) varoma++;
            if (photoIds.Contains(recipe.Id)) withPhoto++;
            if (favoriteIds.Contains(recipe.Id)) favorites++;

            if (byCategory.ContainsKey(recipe.Category))
            {
                byCategory[recipe.Category]++;
            }
            else
            {
                byCategory[RecipeCategories.Autres]++;
            }

            if (!string.IsNullOrWhiteSpace(recipe.Source))
            {
                bySource[recipe.Source] = bySource.TryGetValue(recipe.Source, out var c) ? c + 1 : 1;
            }
        }

        return new RecipeFilterCounts(recipes.Count, keto, varoma, withPhoto, favorites, byCategory, bySource);
    }
    public static IReadOnlyList<Recipe> Apply(
        IReadOnlyList<Recipe> recipes,
        RecipeFilter filter,
        IReadOnlySet<string> photoIds,
        IReadOnlySet<string> favoriteIds)
    {
        IEnumerable<Recipe> query = recipes;

        if (!string.IsNullOrWhiteSpace(filter.Category))
        {
            query = query.Where(r => string.Equals(r.Category, filter.Category, StringComparison.Ordinal));
        }

        if (filter.KetoOnly)
        {
            query = query.Where(r => r.IsKeto);
        }

        if (filter.VaromaOnly)
        {
            query = query.Where(r => r.IsVaroma);
        }

        if (filter.WithPhotoOnly)
        {
            query = query.Where(r => photoIds.Contains(r.Id));
        }

        if (filter.FavoritesOnly)
        {
            query = query.Where(r => favoriteIds.Contains(r.Id));
        }

        if (filter.MaxNetCarbsG.HasValue)
        {
            var maxCarbs = filter.MaxNetCarbsG.Value;
            query = query.Where(r => r.Nutrition.NetCarbsG <= maxCarbs);
        }

        if (!string.IsNullOrWhiteSpace(filter.SourceBook))
        {
            query = query.Where(r => string.Equals(r.Source, filter.SourceBook, StringComparison.Ordinal));
        }

        if (!string.IsNullOrWhiteSpace(filter.SearchQuery))
        {
            var tokens = NormalizeForSearch(filter.SearchQuery)
                .Split(' ', StringSplitOptions.RemoveEmptyEntries);

            if (tokens.Length > 0)
            {
                query = query.Where(r => MatchesAllTokens(r, tokens));
            }
        }

        query = filter.SortBy switch
        {
            RecipeSortOption.TotalTimeAsc => query.OrderBy(r => r.TotalTimeMin).ThenBy(r => r.Title, StringComparer.CurrentCultureIgnoreCase),
            RecipeSortOption.NetCarbsAsc => query.OrderBy(r => r.Nutrition.NetCarbsG).ThenBy(r => r.Title, StringComparer.CurrentCultureIgnoreCase),
            _ => query.OrderBy(r => r.Title, StringComparer.CurrentCultureIgnoreCase)
        };

        return query.ToList();
    }

    public static IReadOnlyDictionary<string, int> CountByCategory(IReadOnlyList<Recipe> recipes)
    {
        var counts = RecipeCategories.All.ToDictionary(c => c, _ => 0, StringComparer.Ordinal);
        foreach (var recipe in recipes)
        {
            if (counts.ContainsKey(recipe.Category))
            {
                counts[recipe.Category]++;
            }
            else
            {
                counts[RecipeCategories.Autres]++;
            }
        }

        return counts;
    }

    public static IReadOnlyList<string> GetDistinctSources(IReadOnlyList<Recipe> recipes) =>
        recipes
            .Select(r => r.Source)
            .Where(s => !string.IsNullOrWhiteSpace(s))
            .Distinct(StringComparer.Ordinal)
            .OrderBy(s => s, StringComparer.CurrentCultureIgnoreCase)
            .ToList();

    private static bool MatchesAllTokens(Recipe recipe, string[] tokens)
    {
        var haystack = new StringBuilder();
        haystack.Append(NormalizeForSearch(recipe.Title)).Append(' ');
        haystack.Append(NormalizeForSearch(recipe.Source)).Append(' ');
        foreach (var tag in recipe.Tags)
        {
            haystack.Append(NormalizeForSearch(tag)).Append(' ');
        }
        foreach (var ing in recipe.Ingredients)
        {
            haystack.Append(NormalizeForSearch(ing.Name)).Append(' ');
        }

        var text = haystack.ToString();
        foreach (var token in tokens)
        {
            if (!text.Contains(token, StringComparison.Ordinal))
            {
                return false;
            }
        }

        return true;
    }

    public static string NormalizeForSearch(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return string.Empty;
        }

        var expanded = text.Trim().ToLowerInvariant().Replace("œ", "oe").Replace("æ", "ae");
        var formD = expanded.Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(formD.Length);
        foreach (var ch in formD)
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark)
            {
                sb.Append(ch);
            }
        }

        return sb.ToString();
    }
}
