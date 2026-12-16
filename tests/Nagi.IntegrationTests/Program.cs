using System.Diagnostics;
using Nagi.IntegrationTests;

if (args.Length == 0)
{
    var temp = Directory.CreateTempSubdirectory("nagi-frame-");
    try
    {
        var fallback = temp.CreateSubdirectory(".config/nagi");
        var custom = temp.CreateSubdirectory("custom");
        var config = custom.CreateSubdirectory("nagi");
        File.WriteAllText(Path.Combine(fallback.FullName, "config.toml"), """
            frame = 'none'
            [window_padding]
            top = 3
            bottom = 7
            right = 9
            left = 5
            """);
        File.WriteAllText(Path.Combine(config.FullName, "config.toml"), "frame = 'full'");
        foreach (var mode in new[] { "full", "none" })
        {
            var start = new ProcessStartInfo("dotnet")
            {
                UseShellExecute = false,
                ArgumentList = { typeof(SmokeTest).Assembly.Location, mode },
                Environment = { ["HOME"] = temp.FullName }
            };
            if (mode == "full") start.Environment["XDG_CONFIG_HOME"] = custom.FullName;
            else start.Environment.Remove("XDG_CONFIG_HOME");
            using var child = Process.Start(start) ?? throw new IOException("Could not start GUI test");
            child.WaitForExit();
            if (child.ExitCode != 0) return 1;
        }
        return 0;
    }
    finally { temp.Delete(recursive: true); }
}

var smoke = new SmokeTest(args[0]);
using var timeout = new Timer(_ =>
{
    Console.Error.WriteLine($"Smoke test stalled at {smoke.Status}");
    Environment.Exit(1);
}, null, 15000, Timeout.Infinite);
string[] options = ["--clean", "-n", "-i", "NONE"];
if (args[0] == "none")
    options = [.. options, "--cmd", "lua vim.o.guifont = 'PlemolJP Console NF:h15,Menlo:h15'"];
int status = Nagi.Program.Run(options, smoke.Advance, background: true);
if (status == 0) smoke.Verify();
return status;
