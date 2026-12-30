using System.Text.Json;
using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

public sealed record SyncMergeResult(
    RecipeChangeSet Merged,
    bool DiffersFromRemote,
    bool DiffersFromLocal);

/// <summary>
/// Fusion déterministe Last-Write-Wins (par identifiant et horodatage UTC) entre changements locaux et distants.
/// Garantit qu'une ré-extraction Mac n'écrase jamais les éditions, suppressions, favoris, photos ou courses iPhone/iPad.
/// </summary>
public static class SyncMerger
{
    public static SyncMergeResult Merge(RecipeChangeSet local, RecipeChangeSet remote)
    {
        var merged = new RecipeChangeSet
        {
            SchemaVersion = Math.Max(local.SchemaVersion, remote.SchemaVersion)
        };

        // 1. Upserts (plus récent gagne ; à égalité exacte, ordre déterministe par JSON canonique)
        foreach (var id in local.Upserts.Keys.Union(remote.Upserts.Keys, StringComparer.Ordinal))
        {
            var hasL = local.Upserts.TryGetValue(id, out var lVal) && lVal is not null && lVal.Recipe is not null;
            var hasR = remote.Upserts.TryGetValue(id, out var rVal) && rVal is not null && rVal.Recipe is not null;
            if (!hasL && !hasR) continue;

            var winner = (hasL, hasR) switch
            {
                (true, false) => CloneUpsert(lVal!),
                (false, true) => CloneUpsert(rVal!),
                _ => PickLatest(lVal!, rVal!, x => x.UpdatedAtUtc, CloneUpsert)
            };

            merged.Upserts[id] = winner;
        }

        // 2. Deletes (date de suppression la plus récente gagne)
        foreach (var id in local.Deletes.Keys.Union(remote.Deletes.Keys, StringComparer.Ordinal))
        {
            var hasL = local.Deletes.TryGetValue(id, out var lDel);
            var hasR = remote.Deletes.TryGetValue(id, out var rDel);
            merged.Deletes[id] = (hasL, hasR) switch
            {
                (true, false) => lDel,
                (false, true) => rDel,
                _ => lDel >= rDel ? lDel : rDel
            };
        }

        // 3. Favorites
        foreach (var id in local.Favorites.Keys.Union(remote.Favorites.Keys, StringComparer.Ordinal))
        {
            var hasL = local.Favorites.TryGetValue(id, out var lFav);
            var hasR = remote.Favorites.TryGetValue(id, out var rFav);
            merged.Favorites[id] = (hasL, hasR) switch
            {
                (true, false) => CloneFavorite(lFav!),
                (false, true) => CloneFavorite(rFav!),
                _ => PickLatest(lFav!, rFav!, x => x.UpdatedAtUtc, CloneFavorite)
            };
        }

        // 4. UserPhotos
        foreach (var id in local.UserPhotos.Keys.Union(remote.UserPhotos.Keys, StringComparer.Ordinal))
        {
            var hasL = local.UserPhotos.TryGetValue(id, out var lPhoto);
            var hasR = remote.UserPhotos.TryGetValue(id, out var rPhoto);
            merged.UserPhotos[id] = (hasL, hasR) switch
            {
                (true, false) => CloneUserPhoto(lPhoto!),
                (false, true) => CloneUserPhoto(rPhoto!),
                _ => PickLatest(lPhoto!, rPhoto!, x => x.UpdatedAtUtc, CloneUserPhoto)
            };
        }

        // 5. ShoppingItems
        foreach (var id in local.ShoppingItems.Keys.Union(remote.ShoppingItems.Keys, StringComparer.Ordinal))
        {
            var hasL = local.ShoppingItems.TryGetValue(id, out var lItem);
            var hasR = remote.ShoppingItems.TryGetValue(id, out var rItem);
            merged.ShoppingItems[id] = (hasL, hasR) switch
            {
                (true, false) => lItem!.Clone(),
                (false, true) => rItem!.Clone(),
                _ => PickLatest(lItem!, rItem!, x => x.UpdatedAtUtc, x => x.Clone())
            };
        }

        var mergedKey = CanonicalSerialize(merged);
        var differsFromLocal = !string.Equals(mergedKey, CanonicalSerialize(local), StringComparison.Ordinal);
        var differsFromRemote = !string.Equals(mergedKey, CanonicalSerialize(remote), StringComparison.Ordinal);

        return new SyncMergeResult(merged, differsFromRemote, differsFromLocal);
    }

    public static IReadOnlyList<Recipe> MaterializeRecipes(
        IReadOnlyList<Recipe> baseRecipes,
        RecipeChangeSet changes)
    {
        var byId = new Dictionary<string, Recipe>(StringComparer.Ordinal);

        foreach (var recipe in baseRecipes)
        {
            if (IsDeleted(recipe.Id, changes))
            {
                continue;
            }

            byId[recipe.Id] = recipe;
        }

        foreach (var (id, upsert) in changes.Upserts)
        {
            if (IsDeleted(id, changes))
            {
                continue;
            }

            byId[id] = upsert.Recipe;
        }

        return byId.Values.ToList();
    }

    public static HashSet<string> GetActiveFavorites(RecipeChangeSet changes) =>
        changes.Favorites
            .Where(kv => kv.Value.IsFavorite)
            .Select(kv => kv.Key)
            .ToHashSet(StringComparer.Ordinal);

    public static IReadOnlyList<ShoppingItem> GetActiveShoppingItems(RecipeChangeSet changes) =>
        changes.ShoppingItems.Values
            .Where(item => !item.IsDeleted)
            .OrderBy(item => item.IsChecked)
            .ThenBy(item => item.Name, StringComparer.CurrentCultureIgnoreCase)
            .ToList();

    private static bool IsDeleted(string id, RecipeChangeSet changes)
    {
        if (!changes.Deletes.TryGetValue(id, out var deletedAt))
        {
            return false;
        }

        // À égalité exacte entre upsert et delete, l'upsert l'emporte de façon déterministe.
        if (changes.Upserts.TryGetValue(id, out var upsert) && upsert.UpdatedAtUtc >= deletedAt)
        {
            return false;
        }

        return true;
    }

    private static T PickLatest<T>(T a, T b, Func<T, DateTimeOffset> getTimestamp, Func<T, T> clone)
    {
        var ta = getTimestamp(a);
        var tb = getTimestamp(b);
        if (ta > tb)
        {
            return clone(a);
        }

        if (tb > ta)
        {
            return clone(b);
        }

        // Égalité parfaite : comparaison lexicographique du JSON pour garantir la commutativité Merge(a,b) == Merge(b,a).
        var ja = JsonSerializer.Serialize(a, RecipeJsonExchangeService.JsonOptions);
        var jb = JsonSerializer.Serialize(b, RecipeJsonExchangeService.JsonOptions);
        return string.CompareOrdinal(ja, jb) >= 0 ? clone(a) : clone(b);
    }

    private static string CanonicalSerialize(RecipeChangeSet cs)
    {
        var ordered = new RecipeChangeSet
        {
            SchemaVersion = cs.SchemaVersion,
            Upserts = cs.Upserts.OrderBy(k => k.Key, StringComparer.Ordinal).ToDictionary(k => k.Key, k => k.Value, StringComparer.Ordinal),
            Deletes = cs.Deletes.OrderBy(k => k.Key, StringComparer.Ordinal).ToDictionary(k => k.Key, k => k.Value, StringComparer.Ordinal),
            Favorites = cs.Favorites.OrderBy(k => k.Key, StringComparer.Ordinal).ToDictionary(k => k.Key, k => k.Value, StringComparer.Ordinal),
            UserPhotos = cs.UserPhotos.OrderBy(k => k.Key, StringComparer.Ordinal).ToDictionary(k => k.Key, k => k.Value, StringComparer.Ordinal),
            ShoppingItems = cs.ShoppingItems.OrderBy(k => k.Key, StringComparer.Ordinal).ToDictionary(k => k.Key, k => k.Value, StringComparer.Ordinal)
        };
        return JsonSerializer.Serialize(ordered, RecipeJsonExchangeService.JsonOptions);
    }

    private static RecipeUpsert CloneUpsert(RecipeUpsert u) => new()
    {
        UpdatedAtUtc = u.UpdatedAtUtc,
        Recipe = RecipeJsonExchangeService.Normalize(u.Recipe ?? new Recipe())
    };

    private static FavoriteEntry CloneFavorite(FavoriteEntry f) => new()
    {
        IsFavorite = f.IsFavorite,
        UpdatedAtUtc = f.UpdatedAtUtc
    };

    private static UserPhotoEntry CloneUserPhoto(UserPhotoEntry p) => new()
    {
        FileName = p.FileName,
        ContentType = p.ContentType,
        Kind = p.Kind,
        W = p.W,
        H = p.H,
        Sha1 = p.Sha1,
        UpdatedAtUtc = p.UpdatedAtUtc,
        IsDeleted = p.IsDeleted
    };
}
