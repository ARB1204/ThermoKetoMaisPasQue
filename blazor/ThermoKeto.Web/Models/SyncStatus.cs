namespace ThermoKeto.Web.Models;

public enum SyncState
{
    Idle,
    Syncing,
    Synced,
    Offline,
    NeedsReconnect,
    Error
}

public sealed record SyncStatus(
    SyncState State,
    DateTimeOffset? LastSyncUtc = null,
    int PendingChangesCount = 0,
    string? Message = null);
