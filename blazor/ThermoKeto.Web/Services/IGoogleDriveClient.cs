namespace ThermoKeto.Web.Services;

public sealed record DriveFileInfo(
    string Id,
    string Name,
    string? Md5Checksum,
    string? ModifiedTime);

public sealed class GoogleDriveUnauthorizedException()
    : Exception("Jeton Google Drive expiré ou invalide (HTTP 401).");

/// <summary>
/// Contrat REST minimal pour lire/écrire le dossier ThermoKeto/ sur Google Drive v3.
/// </summary>
public interface IGoogleDriveClient
{
    Task<string> EnsureFolderAsync(string token, string folderName, string? parentId = null, CancellationToken ct = default);
    Task<IReadOnlyList<DriveFileInfo>> ListFilesInFolderAsync(string token, string folderId, CancellationToken ct = default);
    Task<string> DownloadTextAsync(string token, string fileId, CancellationToken ct = default);
    Task<byte[]> DownloadBytesAsync(string token, string fileId, CancellationToken ct = default);
    Task<DriveFileInfo> UploadFileAsync(
        string token,
        string folderId,
        string fileName,
        string contentType,
        byte[] content,
        string? existingFileId = null,
        CancellationToken ct = default);
}
