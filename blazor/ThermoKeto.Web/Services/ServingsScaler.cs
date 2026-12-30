using System.Globalization;

namespace ThermoKeto.Web.Services;

/// <summary>
/// Calcul et formatage culinaire français des quantités selon le nombre de portions.
/// </summary>
public static class ServingsScaler
{
    private static readonly CultureInfo FrenchCulture = CultureInfo.GetCultureInfo("fr-FR");

    public static double ScaleQuantity(double qty, int baseServings, int targetServings)
    {
        if (qty <= 0)
        {
            return 0;
        }

        if (baseServings <= 0 || targetServings <= 0)
        {
            return qty;
        }

        return qty * targetServings / baseServings;
    }

    public static string FormatQuantity(double qty)
    {
        if (qty <= 0)
        {
            return string.Empty;
        }

        if (Math.Abs(qty - 0.25) < 0.02)
        {
            return "¼";
        }

        if (Math.Abs(qty - 0.5) < 0.02)
        {
            return "½";
        }

        if (Math.Abs(qty - 0.75) < 0.02)
        {
            return "¾";
        }

        var rounded = Math.Round(qty, 1, MidpointRounding.AwayFromZero);
        if (Math.Abs(rounded - Math.Round(rounded)) < 0.001)
        {
            return Math.Round(rounded).ToString("0", FrenchCulture);
        }

        return rounded.ToString("0.#", FrenchCulture);
    }

    public static string FormatDuration(int totalSeconds)
    {
        if (totalSeconds <= 0)
        {
            return "00:00";
        }

        var ts = TimeSpan.FromSeconds(totalSeconds);
        return ts.TotalHours >= 1
            ? $"{(int)ts.TotalHours:D2}:{ts.Minutes:D2}:{ts.Seconds:D2}"
            : $"{ts.Minutes:D2}:{ts.Seconds:D2}";
    }
}
