using System.Diagnostics;

namespace Nagi.IntegrationTests;

public class WindowTests
{
    [Test]
    [Arguments("full")]
    [Arguments("none")]
    [NotInParallel]
    public async Task RenderEditor(string mode)
    {
        var temp = Directory.CreateTempSubdirectory("nagi-frame-");
        try
        {
            File.WriteAllText(Path.Combine(temp.FullName, "sample.svg"), """
                <svg xmlns="http://www.w3.org/2000/svg" width="120" height="32">
                  <rect width="120" height="32" fill="red"/>
                </svg>
                """);
            var fallback = temp.CreateSubdirectory(".config/nagi");
            var custom = temp.CreateSubdirectory("custom");
            var config = custom.CreateSubdirectory("nagi");
            File.WriteAllText(Path.Combine(fallback.FullName, "config.toml"), """"
                frame = 'none'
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
            File.WriteAllText(Path.Combine(config.FullName, "config.toml"), "frame = 'full'");
            var start = new ProcessStartInfo("dotnet")
            {
                UseShellExecute = false,
                ArgumentList = { typeof(SmokeTest).Assembly.Location, "--gui", mode },
                Environment = { ["HOME"] = temp.FullName }
            };
            if (mode == "full") start.Environment["XDG_CONFIG_HOME"] = custom.FullName;
            else start.Environment.Remove("XDG_CONFIG_HOME");
            using var child = Process.Start(start) ?? throw new IOException("Could not start GUI test");
            await child.WaitForExitAsync();
            await Assert.That(child.ExitCode).IsEqualTo(0);
        }
        finally { temp.Delete(recursive: true); }
    }
}
