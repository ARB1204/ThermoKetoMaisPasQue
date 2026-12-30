namespace ThermoKeto.Web.Services;

/// <summary>
/// Minuteur Thermomix TM6 pilotable en mode cuisson guidée (et testable de façon déterministe via Tick()).
/// </summary>
public sealed class CookingTimerService : IDisposable
{
    private readonly bool _useBackgroundLoop;
    private System.Timers.Timer? _timer;

    public CookingTimerService(bool useBackgroundLoop = true)
    {
        _useBackgroundLoop = useBackgroundLoop;
    }

    public int TotalSeconds { get; private set; }
    public int RemainingSeconds { get; private set; }
    public bool IsRunning { get; private set; }
    public bool IsCompleted { get; private set; }

    public event Action? OnTick;
    public event Action? OnCompleted;

    public void Load(int seconds)
    {
        Pause();
        TotalSeconds = Math.Max(0, seconds);
        RemainingSeconds = TotalSeconds;
        IsCompleted = false;
        OnTick?.Invoke();
    }

    public void Start()
    {
        if (IsRunning || RemainingSeconds <= 0)
        {
            return;
        }

        IsCompleted = false;
        IsRunning = true;

        if (_useBackgroundLoop)
        {
            _timer ??= CreateSystemTimer();
            _timer.Start();
        }

        OnTick?.Invoke();
    }

    public void Pause()
    {
        if (!IsRunning)
        {
            return;
        }

        IsRunning = false;
        _timer?.Stop();
        OnTick?.Invoke();
    }

    public void Reset()
    {
        Pause();
        RemainingSeconds = TotalSeconds;
        IsCompleted = false;
        OnTick?.Invoke();
    }

    public void AddSeconds(int delta)
    {
        RemainingSeconds = Math.Max(0, RemainingSeconds + delta);
        if (RemainingSeconds > TotalSeconds)
        {
            TotalSeconds = RemainingSeconds;
        }
        if (RemainingSeconds > 0)
        {
            IsCompleted = false;
        }

        OnTick?.Invoke();
    }

    public void Tick()
    {
        if (!IsRunning)
        {
            return;
        }

        if (RemainingSeconds > 0)
        {
            RemainingSeconds--;
        }

        if (RemainingSeconds <= 0)
        {
            RemainingSeconds = 0;
            IsRunning = false;
            _timer?.Stop();

            if (!IsCompleted)
            {
                IsCompleted = true;
                OnTick?.Invoke();
                OnCompleted?.Invoke();
                return;
            }
        }

        OnTick?.Invoke();
    }

    private System.Timers.Timer CreateSystemTimer()
    {
        var timer = new System.Timers.Timer(1000) { AutoReset = true };
        timer.Elapsed += (_, _) => Tick();
        return timer;
    }

    public void Dispose()
    {
        if (_timer is not null)
        {
            _timer.Stop();
            _timer.Dispose();
            _timer = null;
        }
    }
}
