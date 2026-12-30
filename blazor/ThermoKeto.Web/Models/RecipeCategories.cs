namespace ThermoKeto.Web.Models;

/// <summary>
/// Constantes métier strictes alignées avec le pipeline d'extraction ThermoKeto.
/// </summary>
public static class RecipeCategories
{
    public const string SoupesEtPotages = "Soupes & Potages";
    public const string PoissonsEtVaroma = "Poissons & Varoma";
    public const string PlatsCetogenes = "Plats Cétogènes";
    public const string GateauxEtDesserts = "Gâteaux & Desserts Classiques";
    public const string PainsEtPates = "Pains & Pâtes";
    public const string Autres = "Autres";

    public const string DefaultIllustration = "plat";
    public const string DefaultDifficulty = "Facile";

    public static readonly IReadOnlyList<string> All =
    [
        SoupesEtPotages,
        PoissonsEtVaroma,
        PlatsCetogenes,
        GateauxEtDesserts,
        PainsEtPates,
        Autres
    ];

    public static readonly IReadOnlyList<string> Illustrations =
    [
        "plat",
        "soupe",
        "poisson",
        "cake",
        "chocolat",
        "millefeuille",
        "pain",
        "beurre"
    ];

    public static readonly IReadOnlyList<string> Difficulties =
    [
        "Facile",
        "Moyen",
        "Difficile"
    ];

    public static readonly IReadOnlyDictionary<string, string> IllustrationLabels = new Dictionary<string, string>
    {
        ["plat"] = "Plat principal",
        ["soupe"] = "Soupe & Velouté",
        ["poisson"] = "Poisson & Varoma",
        ["cake"] = "Gâteau & Cake",
        ["chocolat"] = "Chocolat & Fondant",
        ["millefeuille"] = "Pâtisserie fine",
        ["pain"] = "Pain & Brioche",
        ["beurre"] = "Sauce & Condiments"
    };
}
