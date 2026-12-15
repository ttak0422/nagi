using Tomlyn;
using Tomlyn.Model;

namespace Nagi.Configuration;

enum WindowFrame { Full, None }

readonly record struct Settings(WindowFrame Frame)
{
    public static Settings Load()
    {
        var root = Environment.GetEnvironmentVariable("XDG_CONFIG_HOME");
        if (string.IsNullOrEmpty(root) || !Path.IsPathFullyQualified(root))
        {
            var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (string.IsNullOrEmpty(home)) return default;
            root = Path.Combine(home, ".config");
        }
        return Load(Path.Combine(root, "nagi", "config.toml"), Console.Error);
    }

    internal static Settings Load(string path, TextWriter errors)
    {
        try
        {
            var table = TomlSerializer.Deserialize<TomlTable>(File.ReadAllText(path));
            if (table == null || !table.TryGetValue("frame", out var frame)) return default;
            return frame switch
            {
                "none" => new(WindowFrame.None),
                "full" => new(WindowFrame.Full),
                _ => throw new FormatException("frame must be \"full\" or \"none\"")
            };
        }
        catch (FileNotFoundException) { return default; }
        catch (DirectoryNotFoundException) { return default; }
        catch (Exception error) when (error is TomlException or FormatException or IOException or UnauthorizedAccessException)
        {
            errors.WriteLine($"Nagi: {path}: {error.Message} (using defaults)");
            return default;
        }
    }
}
