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
        ["plat"] = "linear-gradient(135deg, rgba(76,116,52,0.16), rgba(130,47,80,0.12))",
        ["soupe"] = "linear-gradient(135deg, rgba(224,132,54,0.20), rgba(246,198,110,0.20))",
        ["poisson"] = "linear-gradient(135deg, rgba(47,111,148,0.18), rgba(114,186,222,0.22))",
        ["crevettes"] = "linear-gradient(135deg, rgba(218,104,84,0.18), rgba(114,186,222,0.18))",
        ["viande"] = "linear-gradient(135deg, rgba(130,47,80,0.19), rgba(154,84,62,0.20))",
        ["porc"] = "linear-gradient(135deg, rgba(182,96,68,0.18), rgba(222,158,102,0.20))",
        ["volaille"] = "linear-gradient(135deg, rgba(206,144,58,0.20), rgba(131,184,93,0.16))",
        ["oeufs"] = "linear-gradient(135deg, rgba(232,184,62,0.20), rgba(131,184,93,0.16))",
        ["legumes"] = "linear-gradient(135deg, rgba(76,116,52,0.20), rgba(216,138,62,0.16))",
        ["salade"] = "linear-gradient(135deg, rgba(76,136,68,0.18), rgba(164,208,112,0.22))",
        ["fromage"] = "linear-gradient(135deg, rgba(228,176,58,0.20), rgba(186,128,72,0.16))",
        ["burger"] = "linear-gradient(135deg, rgba(176,94,54,0.18), rgba(228,176,78,0.20))",
        ["pizza"] = "linear-gradient(135deg, rgba(204,78,56,0.18), rgba(236,184,78,0.20))",
        ["cake"] = "linear-gradient(135deg, rgba(196,120,48,0.16), rgba(214,108,149,0.18))",
        ["chocolat"] = "linear-gradient(135deg, rgba(108,58,42,0.22), rgba(130,47,80,0.18))",
        ["millefeuille"] = "linear-gradient(135deg, rgba(206,148,54,0.18), rgba(244,218,148,0.24))",
        ["pain"] = "linear-gradient(135deg, rgba(182,110,48,0.19), rgba(232,184,116,0.22))",
        ["beurre"] = "linear-gradient(135deg, rgba(214,174,64,0.20), rgba(244,230,152,0.26))",
        ["boisson"] = "linear-gradient(135deg, rgba(130,47,80,0.18), rgba(214,108,149,0.20))"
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
