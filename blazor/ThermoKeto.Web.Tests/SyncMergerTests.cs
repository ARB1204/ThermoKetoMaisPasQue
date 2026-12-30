using ThermoKeto.Web.Models;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public class SyncMergerTests
{
    private static readonly DateTimeOffset T1 = new(2026, 12, 30, 8, 0, 0, TimeSpan.Zero);
    private static readonly DateTimeOffset T2 = new(2026, 12, 30, 9, 0, 0, TimeSpan.Zero);
    private static readonly DateTimeOffset T3 = new(2026, 12, 30, 10, 0, 0, TimeSpan.Zero);

    private static Recipe MakeRecipe(string id, string title) => new()
    {
        Id = id,
        Title = title,
        Category = RecipeCategories.PlatsCetogenes
    };

    [Fact]
    public void MaterializeRecipes_PreservesMacAdditionsAndPhoneEditsAndDeletes()
    {
        var baseRecipes = new List<Recipe>
        {
            MakeRecipe("r1", "Recette 1 originale"),
            MakeRecipe("r2", "Recette 2 à supprimer"),
            MakeRecipe("r3", "Nouvelle recette Mac")
        };

        var changes = new RecipeChangeSet
        {
            Upserts =
            {
                ["r1"] = new RecipeUpsert { UpdatedAtUtc = T2, Recipe = MakeRecipe("r1", "Recette 1 éditée iPhone") },
                ["r4"] = new RecipeUpsert { UpdatedAtUtc = T2, Recipe = MakeRecipe("r4", "Recette perso iPhone") }
            },
            Deletes =
            {
                ["r2"] = T2
            }
        };

        var result = SyncMerger.MaterializeRecipes(baseRecipes, changes);

        Assert.Equal(3, result.Count);
        Assert.Contains(result, r => r.Id == "r1" && r.Title == "Recette 1 éditée iPhone");
        Assert.DoesNotContain(result, r => r.Id == "r2");
        Assert.Contains(result, r => r.Id == "r3" && r.Title == "Nouvelle recette Mac");
        Assert.Contains(result, r => r.Id == "r4" && r.Title == "Recette perso iPhone");
    }

    [Fact]
    public void MaterializeRecipes_UpsertAfterDeleteResurrects_DeleteAfterUpsertHides()
    {
        var baseRecipes = new List<Recipe> { MakeRecipe("r1", "Base") };

        var resurrected = new RecipeChangeSet
        {
            Deletes = { ["r1"] = T1 },
            Upserts = { ["r1"] = new RecipeUpsert { UpdatedAtUtc = T2, Recipe = MakeRecipe("r1", "Recréée") } }
        };
        var r1 = Assert.Single(SyncMerger.MaterializeRecipes(baseRecipes, resurrected));
        Assert.Equal("Recréée", r1.Title);

        var hidden = new RecipeChangeSet
        {
            Upserts = { ["r1"] = new RecipeUpsert { UpdatedAtUtc = T1, Recipe = MakeRecipe("r1", "Ancienne édition") } },
            Deletes = { ["r1"] = T2 }
        };
        Assert.Empty(SyncMerger.MaterializeRecipes(baseRecipes, hidden));
    }

    [Fact]
    public void Merge_ExactTimestampTie_UpsertWinsDeterministicallyAndIsCommutative()
    {
        var a = new RecipeChangeSet
        {
            Upserts = { ["r1"] = new RecipeUpsert { UpdatedAtUtc = T2, Recipe = MakeRecipe("r1", "Titre A") } }
        };
        var b = new RecipeChangeSet
        {
            Deletes = { ["r1"] = T2 }
        };

        var ab = SyncMerger.Merge(a, b);
        var ba = SyncMerger.Merge(b, a);

        Assert.Single(SyncMerger.MaterializeRecipes([], ab.Merged));
        Assert.Single(SyncMerger.MaterializeRecipes([], ba.Merged));
        Assert.Equal("Titre A", ab.Merged.Upserts["r1"].Recipe.Title);
        Assert.Equal("Titre A", ba.Merged.Upserts["r1"].Recipe.Title);
    }

    [Fact]
    public void Merge_ConcurrentEdits_NewerTimestampWinsAndDistinctRecipesSurvive()
    {
        var local = new RecipeChangeSet
        {
            Upserts =
            {
                ["r1"] = new RecipeUpsert { UpdatedAtUtc = T1, Recipe = MakeRecipe("r1", "Ancien") },
                ["r2"] = new RecipeUpsert { UpdatedAtUtc = T2, Recipe = MakeRecipe("r2", "Local R2") }
            }
        };
        var remote = new RecipeChangeSet
        {
            Upserts =
            {
                ["r1"] = new RecipeUpsert { UpdatedAtUtc = T3, Recipe = MakeRecipe("r1", "Plus récent") },
                ["r3"] = new RecipeUpsert { UpdatedAtUtc = T2, Recipe = MakeRecipe("r3", "Distant R3") }
            }
        };

        var merged = SyncMerger.Merge(local, remote);

        Assert.True(merged.DiffersFromLocal);
        Assert.True(merged.DiffersFromRemote);
        Assert.Equal("Plus récent", merged.Merged.Upserts["r1"].Recipe.Title);
        Assert.Equal("Local R2", merged.Merged.Upserts["r2"].Recipe.Title);
        Assert.Equal("Distant R3", merged.Merged.Upserts["r3"].Recipe.Title);
    }

    [Fact]
    public void Merge_FavoritesUserPhotosAndShoppingItems_RespectLastWriteWinsAndTombstones()
    {
        var local = new RecipeChangeSet
        {
            Favorites =
            {
                ["r1"] = new FavoriteEntry { IsFavorite = true, UpdatedAtUtc = T1 },
                ["r2"] = new FavoriteEntry { IsFavorite = true, UpdatedAtUtc = T2 }
            },
            UserPhotos =
            {
                ["r1"] = new UserPhotoEntry { FileName = "r1.webp", Sha1 = "aaa", UpdatedAtUtc = T1, IsDeleted = false },
                ["r2"] = new UserPhotoEntry { FileName = "", Sha1 = "", UpdatedAtUtc = T3, IsDeleted = true }
            },
            ShoppingItems =
            {
                ["s1"] = new ShoppingItem { Id = "s1", Name = "Beurre", Qty = 100, Unit = "g", IsChecked = false, UpdatedAtUtc = T1 },
                ["s2"] = new ShoppingItem { Id = "s2", Name = "Œufs", Qty = 6, Unit = "pièces", IsChecked = false, UpdatedAtUtc = T2 }
            }
        };

        var remote = new RecipeChangeSet
        {
            Favorites =
            {
                ["r1"] = new FavoriteEntry { IsFavorite = false, UpdatedAtUtc = T2 }
            },
            UserPhotos =
            {
                ["r1"] = new UserPhotoEntry { FileName = "r1.webp", Sha1 = "bbb", UpdatedAtUtc = T2, IsDeleted = false },
                ["r2"] = new UserPhotoEntry { FileName = "r2.webp", Sha1 = "ccc", UpdatedAtUtc = T1, IsDeleted = false }
            },
            ShoppingItems =
            {
                ["s1"] = new ShoppingItem { Id = "s1", Name = "Beurre", Qty = 100, Unit = "g", IsChecked = true, UpdatedAtUtc = T2 },
                ["s3"] = new ShoppingItem { Id = "s3", Name = "Citron", Qty = 2, Unit = "pièces", IsDeleted = true, UpdatedAtUtc = T2 }
            }
        };

        var result = SyncMerger.Merge(local, remote);

        var favs = SyncMerger.GetActiveFavorites(result.Merged);
        Assert.DoesNotContain("r1", favs);
        Assert.Contains("r2", favs);

        Assert.Equal("bbb", result.Merged.UserPhotos["r1"].Sha1);
        Assert.False(result.Merged.UserPhotos["r1"].IsDeleted);
        Assert.True(result.Merged.UserPhotos["r2"].IsDeleted);

        var activeShopping = SyncMerger.GetActiveShoppingItems(result.Merged);
        Assert.Equal(2, activeShopping.Count);
        Assert.True(activeShopping.Single(i => i.Id == "s1").IsChecked);
        Assert.DoesNotContain(activeShopping, i => i.Id == "s3");
    }
}
