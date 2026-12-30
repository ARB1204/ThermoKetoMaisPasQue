using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

public class CookingTimerServiceTests
{
    [Fact]
    public void Timer_LoadStartTickPauseAddAndComplete_BehavesDeterministically()
    {
        using var timer = new CookingTimerService(useBackgroundLoop: false);
        var completedCount = 0;
        var tickCount = 0;
        timer.OnCompleted += () => completedCount++;
        timer.OnTick += () => tickCount++;

        timer.Load(3);
        Assert.Equal(3, timer.TotalSeconds);
        Assert.Equal(3, timer.RemainingSeconds);
        Assert.False(timer.IsRunning);

        timer.Start();
        Assert.True(timer.IsRunning);

        var ticksBefore = tickCount;
        timer.Tick();
        Assert.Equal(2, timer.RemainingSeconds);
        Assert.Equal(ticksBefore + 1, tickCount);

        timer.Pause();
        timer.Tick();
        Assert.Equal(2, timer.RemainingSeconds);

        timer.AddSeconds(1);
        Assert.Equal(3, timer.RemainingSeconds);

        timer.Start();
        timer.Tick();
        timer.Tick();
        timer.Tick();

        Assert.Equal(0, timer.RemainingSeconds);
        Assert.False(timer.IsRunning);
        Assert.True(timer.IsCompleted);
        Assert.Equal(1, completedCount);

        // Extra tick after completion must not fire OnCompleted again
        timer.Tick();
        Assert.Equal(1, completedCount);

        timer.Reset();
        Assert.Equal(3, timer.RemainingSeconds);
        Assert.False(timer.IsCompleted);
    }
}
