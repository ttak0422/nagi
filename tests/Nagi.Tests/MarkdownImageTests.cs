using Nagi.Neovim;

namespace Nagi.Tests;

public class MarkdownImageTests
{
    [Test]
    [Arguments("http://example.invalid/a.png", true)]
    [Arguments("https://example.invalid/a.png", false)]
    [Arguments("https://user@example.invalid/a.png", true)]
    [Arguments("file:///tmp/a.png", true)]
    public async Task RejectUnsupportedRequests(string path, bool remote)
    {
        await Assert.That(await MarkdownImage.Load(path, remote)).IsNull();
    }

    [Test]
    public async Task LocalImagesAreIndependentOfNetworkSettings()
    {
        var path = Path.GetTempFileName();
        try
        {
            await File.WriteAllTextAsync(path, "<svg xmlns='http://www.w3.org/2000/svg'/>");
            await Assert.That(await MarkdownImage.Load(path, false)).StartsWith("data:image/svg+xml;base64,");
            await File.WriteAllTextAsync(path, "not an image");
            await Assert.That(await MarkdownImage.Load(path, false)).IsNull();
            using (var file = File.OpenWrite(path)) file.SetLength(8 * 1024 * 1024 + 1);
            await Assert.That(await MarkdownImage.Load(path, false)).IsNull();
        }
        finally { File.Delete(path); }
    }
}
