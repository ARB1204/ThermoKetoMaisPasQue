namespace ThermoKeto.Web.Models;

public enum RecipeSortOption
{
    TitleAsc,
    TotalTimeAsc,
    NetCarbsAsc
}

public sealed class RecipeFilter
{
    public string SearchQuery { get; set; } = string.Empty;
    public string? Category { get; set; }
    public bool KetoOnly { get; set; }
    public bool VaromaOnly { get; set; }
    public bool WithPhotoOnly { get; set; }
    public bool FavoritesOnly { get; set; }
    public double? MaxNetCarbsG { get; set; }
    public string? SourceBook { get; set; }
    public RecipeSortOption SortBy { get; set; } = RecipeSortOption.TitleAsc;

    public bool HasActiveFilters =>
        !string.IsNullOrWhiteSpace(SearchQuery)
        || !string.IsNullOrWhiteSpace(Category)
        || KetoOnly
        || VaromaOnly
        || WithPhotoOnly
        || FavoritesOnly
        || MaxNetCarbsG.HasValue
        || !string.IsNullOrWhiteSpace(SourceBook);

    public void Reset()
    {
        SearchQuery = string.Empty;
        Category = null;
        KetoOnly = false;
        VaromaOnly = false;
        WithPhotoOnly = false;
        FavoritesOnly = false;
        MaxNetCarbsG = null;
        SourceBook = null;
        SortBy = RecipeSortOption.TitleAsc;
    }
}
