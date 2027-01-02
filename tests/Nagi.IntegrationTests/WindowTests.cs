using System.Diagnostics;

namespace Nagi.IntegrationTests;

public class WindowTests
{
    [Test]
    [Arguments("full")]
    [Arguments("none")]
    [Arguments("crt")]
    [Arguments("background")]
    [Arguments("pdf")]
    [Arguments("media")]
    [Arguments("mirror")]
    [Arguments("arrows")]
    [NotInParallel]
    public async Task RenderEditor(string mode)
    {
        var temp = Directory.CreateTempSubdirectory("nagi-frame-");
        try
        {
            var webFile = Path.Combine(temp.FullName, "日本語 test.html");
            File.WriteAllText(webFile, "<title>Web ready</title>");
            File.WriteAllText(Path.Combine(temp.FullName, "sample.svg"), """
                <svg xmlns="http://www.w3.org/2000/svg" width="120" height="120">
                  <rect width="120" height="120" fill="red"/>
                </svg>
                """);
            File.WriteAllText(Path.Combine(temp.FullName, "figure.svg"), """
                <svg xmlns="http://www.w3.org/2000/svg" width="640" height="160">
                  <rect width="640" height="160" fill="red"/>
                </svg>
                """);
            // Two 140 ms frames, red then green.
            File.WriteAllBytes(Path.Combine(temp.FullName, "two.gif"), Convert.FromBase64String(
                "R0lGODlhDAAMAPAAAP8AAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQADgAAACwAAAAADAAMAAACCoSPqcvtD6OclBUAIfkEAA4AAAAsAAAAAAwADACAAP8AAAAAAgqEj6nL7Q+jnJQVADs="));
            File.WriteAllBytes(Path.Combine(temp.FullName, "two.webp"), Convert.FromBase64String(
                "UklGRsQAAABXRUJQVlA4WAoAAAACAAAACwAACwAAQU5JTQYAAAD/////AABBTk1GSAAAAAAAAAAAAAsAAAsAAIwAAAJWUDggMAAAANABAJ0BKgwADAACADQloAJ0ugH4AAOwAP7wxAv/ILlhdcjX/yA/5Af8gP/48gAAAEFOTUZIAAAAAAAAAAAACwAACwAAjAAAAFZQOCAwAAAAFAIAnQEqDAAMAAAANCWgAnS6AfgB+AADyAD+5mnf+1oDg1X+Z//774UR26/zFAAA"));
            var fallback = temp.CreateSubdirectory(".config/nagi");
            var custom = temp.CreateSubdirectory("custom");
            var config = custom.CreateSubdirectory("nagi");
            File.WriteAllText(Path.Combine(fallback.FullName, "config.toml"), """"
                frame = 'none'
                [cursor]
                smear = false
                duration = 0.18
                easing = 'linear'
                [web]
                persistent = false
                [pdf]
                scrollbars = false
                cursor = false
                [window_padding]
                top = 3
                bottom = 7
                right = 9
                left = 5
                [markdown.heading_scale]
                h5 = 1.7

                [markdown.code]
                tab_foreground = "#ab87de"
                tab_background = "#36394a"
                [markdown.code.dark]
                background = "#212332"
                [markdown.code.light]
                tab_background = "#afcddd"

                [markdown.mermaid]
                css = """
                .pele {
                  --node: #ff00ff;
                  --pele-surface: var(--node);
                }
                """
                [markdown.mermaid.dark]
                css = ".pele { --node: #37546a; }"
                [markdown.mermaid.light]
                css = ".pele { --node: #afe1cb; }"
                """");
            if (mode == "background") BackgroundCheck.WriteFixture(config);
            else File.WriteAllText(Path.Combine(config.FullName, "config.toml"),
                mode == "crt" ? """
                    [window_padding]
                    top = 3
                    bottom = 7
                    right = 9
                    left = 5
                    [effects.crt]
                    enabled = true
                    """ : "frame = 'full'");
            var pdfFile = Path.Combine(temp.FullName, "資料 test.pdf");
            if (mode == "media")
                File.WriteAllBytes(pdfFile + ".PNG", Convert.FromBase64String(
                    "iVBORw0KGgoAAAANSUhEUgAAABQAAAAOCAIAAACgpqunAAAAF0lEQVR4nGM40OBANmIY1TyqeVQzJgIARGmkEJ6067kAAAAASUVORK5CYII="));
            var start = new ProcessStartInfo("dotnet")
            {
                UseShellExecute = false,
                ArgumentList = { typeof(SmokeTest).Assembly.Location, "--gui", mode },
                Environment =
                {
                    ["HOME"] = temp.FullName,
                    ["CFFIXED_USER_HOME"] = temp.FullName, // Keep WebKit's persistent profile inside the fixture.
                    ["NAGI_TEST_WINDOW"] = Environment.GetEnvironmentVariable("NAGI_TEST_WINDOW") ?? "hidden",
                    ["NAGI_WEB_FIXTURE"] = webFile,
                    ["NAGI_PDF_FIXTURE"] = pdfFile
                }
            };
            if (mode is "full" or "crt" or "background") start.Environment["XDG_CONFIG_HOME"] = custom.FullName;
            else start.Environment.Remove("XDG_CONFIG_HOME");
            using var child = Process.Start(start) ?? throw new IOException("Could not start GUI test");
            await child.WaitForExitAsync();
            await Assert.That(child.ExitCode).IsEqualTo(0);
        }
        finally { temp.Delete(recursive: true); }
    }
}
