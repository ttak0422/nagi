namespace Nagi.Neovim;

// Never give the preview page file or network access. Only bounded image data
// crosses into the sandbox, without passing cookies or credentials to image hosts.
static class MarkdownImage
{
    const int Limit = 8 * 1024 * 1024;
    static readonly HttpClient Client = new(new HttpClientHandler
    {
        MaxAutomaticRedirections = 3, UseCookies = false, UseDefaultCredentials = false
    });

    public static async Task<string?> Load(string path, bool remote)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(8));
        var ct = timeout.Token;
        try
        {
            if (Path.IsPathFullyQualified(path))
            {
                var length = new FileInfo(path).Length;
                if (length is <= 0 or > Limit) return null;
                await using var stream = File.OpenRead(path);
                byte[] data = new byte[length];
                await stream.ReadExactlyAsync(data, ct);
                return DataUrl(data);
            }
            if (!remote || !Uri.TryCreate(path, UriKind.Absolute, out var url) ||
                url.Scheme != Uri.UriSchemeHttps || url.UserInfo.Length != 0) return null;
            using var response = await Client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct);
            if (!response.IsSuccessStatusCode) return null;
            await response.Content.LoadIntoBufferAsync(Limit, ct);
            return DataUrl(await response.Content.ReadAsByteArrayAsync(ct));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or HttpRequestException
            or OperationCanceledException or ArgumentException or NotSupportedException) { return null; }
    }

    static string? DataUrl(ReadOnlySpan<byte> data)
    {
        string? type = data switch
        {
            [137,80,78,71,13,10,26,10,..] => "png",
            [255,216,255,..] => "jpeg",
            _ when data.StartsWith("GIF8"u8) => "gif",
            _ when data.StartsWith("RIFF"u8) && data.Length >= 12 && data[8..12].SequenceEqual("WEBP"u8) => "webp",
            _ when data[..Math.Min(data.Length, 4096)].IndexOf("<svg"u8) >= 0 => "svg+xml",
            _ => null
        };
        return type is null ? null : $"data:image/{type};base64,{Convert.ToBase64String(data)}";
    }
}
