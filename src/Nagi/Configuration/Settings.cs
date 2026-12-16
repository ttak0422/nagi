using Tomlyn;
using Tomlyn.Serialization;

namespace Nagi.Configuration;

enum WindowFrame { Full, None }

[TomlSerializable(typeof(ConfigFile))]
internal partial class ConfigContext : TomlSerializerContext;

sealed class ConfigFile
{
    [TomlPropertyName("frame")]
    public string? Frame { get; init; }

    [TomlPropertyName("window_padding")]
    public WindowPadding WindowPadding { get; init; }
}

readonly record struct WindowPadding
{
    [TomlPropertyName("top")] public int Top { get; init; }
    [TomlPropertyName("bottom")] public int Bottom { get; init; }
    [TomlPropertyName("right")] public int Right { get; init; }
    [TomlPropertyName("left")] public int Left { get; init; }
}

readonly record struct Settings(WindowFrame Frame, WindowPadding WindowPadding)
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
            var config = TomlSerializer.Deserialize(File.ReadAllText(path), ConfigContext.Default.ConfigFile);
            var frame = config?.Frame switch
            {
                "none" => WindowFrame.None,
                null or "full" => WindowFrame.Full,
                _ => throw new FormatException("frame must be \"full\" or \"none\"")
            };
            var padding = config?.WindowPadding ?? default;
            if (padding is { Top: < 0 } or { Bottom: < 0 } or { Right: < 0 } or { Left: < 0 })
                throw new FormatException("window_padding values must be non-negative pixel counts");
            return new(frame, padding);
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
