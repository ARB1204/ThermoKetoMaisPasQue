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

    public int ActiveFilterCount =>
        (!string.IsNullOrWhiteSpace(SearchQuery) ? 1 : 0)
        + (!string.IsNullOrWhiteSpace(Category) ? 1 : 0)
        + (KetoOnly ? 1 : 0)
        + (VaromaOnly ? 1 : 0)
        + (WithPhotoOnly ? 1 : 0)
        + (FavoritesOnly ? 1 : 0)
        + (MaxNetCarbsG.HasValue ? 1 : 0)
        + (!string.IsNullOrWhiteSpace(SourceBook) ? 1 : 0);

    public bool HasActiveFilters => ActiveFilterCount > 0;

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
