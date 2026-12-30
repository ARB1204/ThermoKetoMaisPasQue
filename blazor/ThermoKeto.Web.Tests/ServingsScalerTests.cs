using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public class ServingsScalerTests
{
    [Theory]
    [InlineData(100, 4, 2, 50)]
    [InlineData(100, 4, 6, 150)]
    [InlineData(1, 2, 1, 0.5)]
    public void ScaleQuantity_ScalesProportionally(double qty, int baseServings, int targetServings, double expected)
    {
        Assert.Equal(expected, ServingsScaler.ScaleQuantity(qty, baseServings, targetServings), 4);
    }

    [Theory]
    [InlineData(0, 4, 8, 0)]
    [InlineData(100, 0, 4, 100)]
    [InlineData(100, -2, 4, 100)]
    [InlineData(100, 4, 0, 100)]
    public void ScaleQuantity_HandlesZeroAndInvalidServingsSafely(double qty, int baseServings, int targetServings, double expected)
    {
        Assert.Equal(expected, ServingsScaler.ScaleQuantity(qty, baseServings, targetServings), 4);
    }

    [Theory]
    [InlineData(0, "")]
    [InlineData(-1, "")]
    [InlineData(0.25, "¼")]
    [InlineData(0.5, "½")]
    [InlineData(0.75, "¾")]
    [InlineData(1.5, "1,5")]
    [InlineData(250, "250")]
    [InlineData(12.34, "12,3")]
    public void FormatQuantity_FormatsCleanFrenchCulinaryValues(double qty, string expected)
    {
        Assert.Equal(expected, ServingsScaler.FormatQuantity(qty));
    }
}
