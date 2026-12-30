using ThermoKeto.Web.Models;

namespace ThermoKeto.Web.Services;

/// <summary>
/// Résolution sémantique parmi les 19 illustrations botaniques stylisées (portage fidèle de la version JS).
/// Garantit qu'un plat de viande, volaille ou légumes n'affiche jamais une illustration de poisson.
/// </summary>
public static class DishIllustrationResolver
{
    private static readonly string[] KwSoup = ["soupe", "veloute", "potage", "bouillon", "bisque", "gaspacho", "minestrone", "consomme", "chowder"];
    private static readonly string[] KwDrink = ["smoothie", "cocktail", "boisson", "vin de ", "infusion", "the glace", "latte", "chocolat chaud", "limonade", "jus de ", "milkshake", "shake", "tisane", "cafe"];
    private static readonly string[] KwBurger = ["burger", "hamburger", "cheeseburger", "kebab", "tacos", "sandwich", "wrap de boeuf", "chaffle"];
    private static readonly string[] KwPizza = ["pizza", "calzone", "focaccia", "flammekueche", "tarte flambee"];
    private static readonly string[] KwSalad = ["salade", "poke bowl", "bowl", "lettuce wrap", "tartare", "taboule", "coleslaw", "carpaccio"];
    private static readonly string[] KwCheese = ["quiche", "halloumi", "crottin", "roquefort", "camembert", "reblochon", "munster", "chevre", "parmesan", "mozzarella", "fromage frais", "fromage rape", "raclette", "fondue au fromage", "tartiflette"];
    private static readonly string[] KwSauce = ["sauce", "mayonnaise", "mayo", "pesto", "hummus", "houmous", "beurre", "aioli", "vinaigrette", "confit", "tapenade", "guacamole", "terrine", "rillettes", "moutarde", "yaourt", "dip"];
    private static readonly string[] KwChoc = ["chocolat", "cacao", "brownie", "truffe", "ganache", "nutella", "moelleux au choc", "fondant au choc"];
    private static readonly string[] KwPastry = ["millefeuille", "creme brulee", "panna cotta", "tiramisu", "cheesecake", "flan", "eclair", "profiterole", "galette des rois"];
    private static readonly string[] KwCake = ["gateau", "geteau", "muffin", "financier", "cookie", "biscuit", "clafoutis", "madeleine", "sorbet", "glace", "crumble", "noatmeal", "bavarois", "charlotte", "fraisier", "mousse aux fruits", "mousse au citron", "framboise"];
    private static readonly string[] KwBread = ["pain", "baguette", "brioche", "cracker", "farine", "crepe", "pancake", "gaufre", "tortilla", "naan", "blini", "crouton", "pate brisee", "pate feuilletee"];
    private static readonly string[] KwShrimp = ["crevette", "gambas", "homard", "langoustine", "moule", "saint-jacques", "fruits de mer", "calamar", "poulpe", "crabe", "scampi", "shrimp", "prawn"];
    private static readonly string[] KwFish = ["saumon", "cabillaud", "truite", "thon", "sardine", "hareng", "dorade", "sole", "colin", "merlu", "maquereau", "anchois", "poisson", "sashimi", "rouget", "bar ", "espadon", "morue", "halibut", "mahi", "salmon", "tuna", "cod"];
    private static readonly string[] KwEggs = ["oeuf", "egg", "omelette", "frittata", "benedict", "brouille", "cocotte", "petit dejeuner", "breakfast"];
    private static readonly string[] KwPoultry = ["poulet", "chicken", "dinde", "volaille", "aile de poulet", "ailes de poulet", "pilon", "nugget", "cordon bleu", "blanc de poulet", "filet de poulet", "turkey"];
    private static readonly string[] KwPork = ["porc", "pork", "bacon", "jambon", "saucisse", "chorizo", "lardon", "smokies", "chipolata", "boudin", "travers", "echine", "filet mignon", "pulled pork", "ham"];
    private static readonly string[] KwRedMeat = ["boeuf", "beef", "agneau", "agnneau", "veau", "viande", "steak", "bourguignon", "boulette", "canard", "magret", "gigot", "entrecote", "bavette", "lapin", "gibier", "bolognaise", "hache", "lamb", "duck", "meatball"];
    private static readonly string[] KwVeg = ["courgette", "poivron", "chou", "brocoli", "poireau", "aubergine", "asperge", "champignon", "epinard", "ratatouille", "gratin", "legume", "celeri", "fenouil", "haricot", "tomate", "avocat", "risotto de chou"];

    private static readonly string[] KwSavoryCake = ["crevette", "saumon", "thon", "jambon", "olive", "fromage", "bacon"];
    private static readonly string[] KwSavoryTart = ["truite", "saumon", "thon", "jambon", "oignon", "poireau", "chevre", "fromage", "tomate", "lardons"];

    private static readonly IReadOnlyDictionary<string, string> Backgrounds = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
    {
        ["plat"] = "linear-gradient(145deg, #2F422B 0%, #432837 56%, #1C151B 100%)",
        ["soupe"] = "linear-gradient(145deg, #753D17 0%, #4E2618 58%, #25130D 100%)",
        ["poisson"] = "linear-gradient(145deg, #17445E 0%, #1C3E58 55%, #0D2030 100%)",
        ["crevettes"] = "linear-gradient(145deg, #682B2E 0%, #2C3D52 56%, #151E2A 100%)",
        ["viande"] = "linear-gradient(145deg, #5F203A 0%, #411B2B 56%, #1E0E16 100%)",
        ["porc"] = "linear-gradient(145deg, #6D3323 0%, #49221B 56%, #22110F 100%)",
        ["volaille"] = "linear-gradient(145deg, #664319 0%, #394022 56%, #1A1F13 100%)",
        ["oeufs"] = "linear-gradient(145deg, #705216 0%, #433E1C 56%, #1E1D11 100%)",
        ["legumes"] = "linear-gradient(145deg, #254D23 0%, #3E3D1E 56%, #162114 100%)",
        ["salade"] = "linear-gradient(145deg, #1F522F 0%, #295936 54%, #112819 100%)",
        ["fromage"] = "linear-gradient(145deg, #6E4E1B 0%, #4E331B 56%, #23180F 100%)",
        ["burger"] = "linear-gradient(145deg, #642E1B 0%, #4A2919 56%, #22130D 100%)",
        ["pizza"] = "linear-gradient(145deg, #73251E 0%, #52281B 56%, #25130F 100%)",
        ["cake"] = "linear-gradient(145deg, #6B2E47 0%, #502D2D 56%, #23141A 100%)",
        ["chocolat"] = "linear-gradient(145deg, #4B241B 0%, #311716 56%, #170B0C 100%)",
        ["millefeuille"] = "linear-gradient(145deg, #66431C 0%, #4E2938 56%, #22131B 100%)",
        ["pain"] = "linear-gradient(145deg, #663D1B 0%, #452917 56%, #20130C 100%)",
        ["beurre"] = "linear-gradient(145deg, #66511C 0%, #413A1C 56%, #1F1C10 100%)",
        ["boisson"] = "linear-gradient(145deg, #6A2442 0%, #451F39 56%, #1E101B 100%)"
    };

    public static string GetBackgroundGradient(string? key)
    {
        if (!string.IsNullOrWhiteSpace(key) && Backgrounds.TryGetValue(key.Trim(), out var bg))
        {
            return bg;
        }

        return Backgrounds["plat"];
    }

    public static string ResolveKey(Recipe? recipe)
    {
        if (recipe is null)
        {
            return "plat";
        }

        var title = " " + RecipeFilterService.NormalizeForSearch(recipe.Title) + " ";
        var cat = recipe.Category ?? string.Empty;
        var ingText = " " + string.Join(" ", (recipe.Ingredients ?? [])
            .Take(5)
            .Where(i => i is not null && !string.IsNullOrWhiteSpace(i.Name))
            .Select(i => RecipeFilterService.NormalizeForSearch(i.Name))) + " ";

        // 1. Priorité au titre
        if (HasAny(title, KwSoup)) return "soupe";
        if (HasAny(title, KwDrink)) return "boisson";
        if (HasAny(title, KwPizza)) return "pizza";
        if (HasAny(title, KwBurger)) return "burger";
        if (HasAny(title, KwChoc)) return "chocolat";
        if (HasAny(title, KwPastry)) return "millefeuille";
        if (HasAny(title, KwShrimp)) return "crevettes";
        if (HasAny(title, KwFish)) return "poisson";
        if (HasAny(title, KwSalad)) return "salade";
        if (HasAny(title, KwEggs)) return "oeufs";
        if (HasAny(title, KwPoultry)) return "volaille";
        if (HasAny(title, KwPork)) return "porc";
        if (HasAny(title, KwRedMeat)) return "viande";
        if (HasAny(title, KwCheese)) return "fromage";
        if (HasAny(title, KwSauce)) return "beurre";
        if (HasAny(title, KwBread)) return "pain";
        if (HasAny(title, KwCake)) return "cake";
        if (title.Contains("cake", StringComparison.Ordinal) && !HasAny(title, KwSavoryCake)) return "cake";
        if (title.Contains("tarte", StringComparison.Ordinal))
        {
            return HasAny(title, KwSavoryTart) ? "fromage" : "millefeuille";
        }
        if (HasAny(title, KwVeg)) return "legumes";

        // 2. Repli sur les 5 premiers ingrédients
        if (HasAny(ingText, KwShrimp)) return "crevettes";
        if (HasAny(ingText, KwFish)) return "poisson";
        if (HasAny(ingText, KwPoultry)) return "volaille";
        if (HasAny(ingText, KwPork)) return "porc";
        if (HasAny(ingText, KwRedMeat)) return "viande";
        if (HasAny(ingText, KwChoc)) return "chocolat";

        // 3. Repli catégorie sûr (jamais poisson sur un plat Varoma sans poisson)
        if (cat == RecipeCategories.SoupesEtPotages) return "soupe";
        if (cat == RecipeCategories.GateauxEtDesserts) return "cake";
        if (cat == RecipeCategories.PainsEtPates) return "pain";

        return string.IsNullOrWhiteSpace(recipe.Illustration)
            ? "plat"
            : recipe.Illustration.Trim().ToLowerInvariant();
    }

    private static bool HasAny(string haystack, string[] keywords)
    {
        foreach (var kw in keywords)
        {
            if (haystack.Contains(kw, StringComparison.Ordinal))
            {
                return true;
            }
        }

        return false;
    }
}
