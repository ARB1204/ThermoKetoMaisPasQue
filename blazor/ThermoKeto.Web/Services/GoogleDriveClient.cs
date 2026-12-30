using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ThermoKeto.Web.Services;

/// <summary>
/// Client Google Drive API v3 en C# pur (HttpClient).
/// </summary>
public sealed class GoogleDriveClient(HttpClient http) : IGoogleDriveClient
{
    private const string FilesApi = "https://www.googleapis.com/drive/v3/files";
    private const string UploadApi = "https://www.googleapis.com/upload/drive/v3/files";

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    public async Task<string> EnsureFolderAsync(string token, string folderName, string? parentId = null, CancellationToken ct = default)
    {
        var escaped = folderName.Replace("'", "\\'");
        var parentClause = string.IsNullOrWhiteSpace(parentId)
            ? "'root' in parents"
            : $"'{parentId}' in parents";

        var query = $"mimeType='application/vnd.google-apps.folder' and name='{escaped}' and {parentClause} and trashed=false";
        var url = $"{FilesApi}?q={Uri.EscapeDataString(query)}&fields=files(id,name)&pageSize=5";

        using var req = CreateAuthRequest(HttpMethod.Get, url, token);
        using var resp = await SendCheckedAsync(req, ct);
        var list = JsonSerializer.Deserialize<DriveFileListDto>(await resp.Content.ReadAsStringAsync(ct), JsonOptions);

        var existing = list?.Files?.FirstOrDefault();
        if (existing is not null && !string.IsNullOrWhiteSpace(existing.Id))
        {
            return existing.Id;
        }

        var metadata = new Dictionary<string, object>
        {
            ["name"] = folderName,
            ["mimeType"] = "application/vnd.google-apps.folder"
        };
        if (!string.IsNullOrWhiteSpace(parentId))
        {
            metadata["parents"] = new[] { parentId };
        }

        using var createReq = CreateAuthRequest(HttpMethod.Post, $"{FilesApi}?fields=id,name", token);
        createReq.Content = new StringContent(JsonSerializer.Serialize(metadata), Encoding.UTF8, "application/json");

        using var createResp = await SendCheckedAsync(createReq, ct);
        var created = JsonSerializer.Deserialize<DriveFileDto>(await createResp.Content.ReadAsStringAsync(ct), JsonOptions);
        return created?.Id ?? throw new InvalidOperationException($"Impossible de créer le dossier Google Drive '{folderName}'.");
    }

    public async Task<IReadOnlyList<DriveFileInfo>> ListFilesInFolderAsync(string token, string folderId, CancellationToken ct = default)
    {
        var results = new List<DriveFileInfo>();
        string? pageToken = null;

        do
        {
            var query = $"'{folderId}' in parents and trashed=false";
            var url = $"{FilesApi}?q={Uri.EscapeDataString(query)}&fields=nextPageToken,files(id,name,md5Checksum,modifiedTime)&pageSize=1000";
            if (!string.IsNullOrWhiteSpace(pageToken))
            {
                url += $"&pageToken={Uri.EscapeDataString(pageToken)}";
            }

            using var req = CreateAuthRequest(HttpMethod.Get, url, token);
            using var resp = await SendCheckedAsync(req, ct);
            var payload = JsonSerializer.Deserialize<DriveFileListDto>(await resp.Content.ReadAsStringAsync(ct), JsonOptions);

            if (payload?.Files is not null)
            {
                foreach (var f in payload.Files)
                {
                    if (!string.IsNullOrWhiteSpace(f.Id) && !string.IsNullOrWhiteSpace(f.Name))
                    {
                        results.Add(new DriveFileInfo(f.Id, f.Name, f.Md5Checksum, f.ModifiedTime));
                    }
                }
            }

            pageToken = payload?.NextPageToken;
        } while (!string.IsNullOrWhiteSpace(pageToken));

        return results;
    }

    public async Task<string> DownloadTextAsync(string token, string fileId, CancellationToken ct = default)
    {
        using var req = CreateAuthRequest(HttpMethod.Get, $"{FilesApi}/{Uri.EscapeDataString(fileId)}?alt=media", token);
        using var resp = await SendCheckedAsync(req, ct);
        return await resp.Content.ReadAsStringAsync(ct);
    }

    public async Task<byte[]> DownloadBytesAsync(string token, string fileId, CancellationToken ct = default)
    {
        using var req = CreateAuthRequest(HttpMethod.Get, $"{FilesApi}/{Uri.EscapeDataString(fileId)}?alt=media", token);
        using var resp = await SendCheckedAsync(req, ct);
        return await resp.Content.ReadAsByteArrayAsync(ct);
    }

    public async Task<DriveFileInfo> UploadFileAsync(
        string token,
        string folderId,
        string fileName,
        string contentType,
        byte[] content,
        string? existingFileId = null,
        CancellationToken ct = default)
    {
        if (!string.IsNullOrWhiteSpace(existingFileId))
        {
            var patchUrl = $"{UploadApi}/{Uri.EscapeDataString(existingFileId)}?uploadType=media&fields=id,name,md5Checksum,modifiedTime";
            using var patchReq = CreateAuthRequest(HttpMethod.Patch, patchUrl, token);
            var byteContent = new ByteArrayContent(content);
            byteContent.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType);
            patchReq.Content = byteContent;

            using var patchResp = await SendCheckedAsync(patchReq, ct);
            var updated = JsonSerializer.Deserialize<DriveFileDto>(await patchResp.Content.ReadAsStringAsync(ct), JsonOptions)
                ?? throw new InvalidOperationException("Réponse Google Drive vide après mise à jour.");
            return new DriveFileInfo(updated.Id, updated.Name, updated.Md5Checksum, updated.ModifiedTime);
        }

        // Création via multipart/related
        var boundary = "thermoketo_" + Guid.NewGuid().ToString("N");
        var metadataJson = JsonSerializer.Serialize(new
        {
            name = fileName,
            parents = new[] { folderId }
        });

        using var ms = new MemoryStream();
        void WriteAscii(string s) => ms.Write(Encoding.UTF8.GetBytes(s));
        WriteAscii($"--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{metadataJson}\r\n");
        WriteAscii($"--{boundary}\r\nContent-Type: {contentType}\r\n\r\n");
        ms.Write(content);
        WriteAscii($"\r\n--{boundary}--\r\n");

        var createUrl = $"{UploadApi}?uploadType=multipart&fields=id,name,md5Checksum,modifiedTime";
        using var createReq = CreateAuthRequest(HttpMethod.Post, createUrl, token);
        var multipart = new ByteArrayContent(ms.ToArray());
        multipart.Headers.ContentType = MediaTypeHeaderValue.Parse($"multipart/related; boundary={boundary}");
        createReq.Content = multipart;

        using var createResp = await SendCheckedAsync(createReq, ct);
        var created = JsonSerializer.Deserialize<DriveFileDto>(await createResp.Content.ReadAsStringAsync(ct), JsonOptions)
            ?? throw new InvalidOperationException("Réponse Google Drive vide après création.");
        return new DriveFileInfo(created.Id, created.Name, created.Md5Checksum, created.ModifiedTime);
    }

    private static HttpRequestMessage CreateAuthRequest(HttpMethod method, string url, string token)
    {
        var req = new HttpRequestMessage(method, url);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        return req;
    }

    private async Task<HttpResponseMessage> SendCheckedAsync(HttpRequestMessage request, CancellationToken ct)
    {
        var resp = await http.SendAsync(request, ct);
        if (resp.StatusCode == HttpStatusCode.Unauthorized)
        {
            resp.Dispose();
            throw new GoogleDriveUnauthorizedException();
        }

        if (!resp.IsSuccessStatusCode)
        {
            var body = await resp.Content.ReadAsStringAsync(ct);
            resp.Dispose();
            throw new HttpRequestException($"Erreur Google Drive ({(int)resp.StatusCode}) : {body}");
        }

        return resp;
    }

    private sealed class DriveFileListDto
    {
        [JsonPropertyName("nextPageToken")]
        public string? NextPageToken { get; set; }

        [JsonPropertyName("files")]
        public List<DriveFileDto>? Files { get; set; }
    }

    private sealed class DriveFileDto
    {
        [JsonPropertyName("id")]
        public string Id { get; set; } = string.Empty;

        [JsonPropertyName("name")]
        public string Name { get; set; } = string.Empty;

        [JsonPropertyName("md5Checksum")]
        public string? Md5Checksum { get; set; }

        [JsonPropertyName("modifiedTime")]
        public string? ModifiedTime { get; set; }
    }
}
