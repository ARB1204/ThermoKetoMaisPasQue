using System.Net;
using System.Text;
using ThermoKeto.Web.Services;
using Xunit;

namespace ThermoKeto.Web.Tests;

internal sealed class StubHttpMessageHandler(Func<HttpRequestMessage, HttpResponseMessage> responder) : HttpMessageHandler
{
    public List<HttpRequestMessage> Requests { get; } = [];

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Requests.Add(request);
        return Task.FromResult(responder(request));
    }
}

public class GoogleDriveClientTests
{
    [Fact]
    public async Task EnsureFolderAsync_ReturnsExistingFolderId_OrCreatesWhenMissing()
    {
        var call = 0;
        var handler = new StubHttpMessageHandler(req =>
        {
            call++;
            if (call == 1)
            {
                return new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new StringContent("""{"files":[]}""", Encoding.UTF8, "application/json")
                };
            }

            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("""{"id":"folder-new-123","name":"ThermoKeto"}""", Encoding.UTF8, "application/json")
            };
        });

        using var http = new HttpClient(handler);
        var client = new GoogleDriveClient(http);

        var id = await client.EnsureFolderAsync("tok-1", "ThermoKeto");

        Assert.Equal("folder-new-123", id);
        Assert.Equal(2, handler.Requests.Count);
        Assert.Equal("Bearer", handler.Requests[0].Headers.Authorization?.Scheme);
        Assert.Equal("tok-1", handler.Requests[0].Headers.Authorization?.Parameter);
        Assert.Equal(HttpMethod.Post, handler.Requests[1].Method);
    }

    [Fact]
    public async Task ListFilesAndUpload_UseCorrectHttpMethodsAndThrowOn401()
    {
        var handler = new StubHttpMessageHandler(req =>
        {
            if (req.Headers.Authorization?.Parameter == "expired")
            {
                return new HttpResponseMessage(HttpStatusCode.Unauthorized);
            }

            if (req.Method == HttpMethod.Get)
            {
                return new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new StringContent(
                        """{"files":[{"id":"f1","name":"recipes-base.json","md5Checksum":"abc","modifiedTime":"2026-12-30T08:00:00Z"}]}""",
                        Encoding.UTF8,
                        "application/json")
                };
            }

            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("""{"id":"f2","name":"recipes-changes.json","md5Checksum":"def"}""", Encoding.UTF8, "application/json")
            };
        });

        using var http = new HttpClient(handler);
        var client = new GoogleDriveClient(http);

        var files = await client.ListFilesInFolderAsync("valid", "folder-1");
        var file = Assert.Single(files);
        Assert.Equal("recipes-base.json", file.Name);
        Assert.Equal("abc", file.Md5Checksum);

        var created = await client.UploadFileAsync("valid", "folder-1", "recipes-changes.json", "application/json", "{}"u8.ToArray(), existingFileId: null);
        Assert.Equal("f2", created.Id);
        Assert.Equal(HttpMethod.Post, handler.Requests[^1].Method);

        await client.UploadFileAsync("valid", "folder-1", "recipes-changes.json", "application/json", "{}"u8.ToArray(), existingFileId: "f2");
        Assert.Equal(HttpMethod.Patch, handler.Requests[^1].Method);

        await Assert.ThrowsAsync<GoogleDriveUnauthorizedException>(
            () => client.ListFilesInFolderAsync("expired", "folder-1"));
    }
}
