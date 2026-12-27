using Tomlyn.Serialization;

namespace Nagi.Configuration;

// Values match the image placement modes in Background.m.
enum BackgroundFit { Cover, Contain, Stretch, None, Tile }

sealed record BackgroundSettings
{
    public static BackgroundSettings Default { get; } = new();

    [TomlPropertyName("image")] public string Image { get; init; } = "";
    [TomlPropertyName("opacity")] public double Opacity { get; init; } = 0.15;
    [TomlPropertyName("fit")] public string Fit { get; init; } = "cover";
    [TomlPropertyName("position")] public string Position { get; init; } = "center";

    internal bool Visible => Image.Length != 0 && Opacity > 0;

    internal BackgroundFit Mode => Fit switch
    {
        "cover" => BackgroundFit.Cover,
        "contain" => BackgroundFit.Contain,
        "stretch" => BackgroundFit.Stretch,
        "none" => BackgroundFit.None,
        "tile" => BackgroundFit.Tile,
        _ => throw new FormatException("background.fit must be cover, contain, stretch, none or tile")
    };

    internal (double X, double Y) Anchor => Position switch
    {
        "top-left" => (0, 0), "top-center" => (0.5, 0), "top-right" => (1, 0),
        "center-left" => (0, 0.5), "center" => (0.5, 0.5), "center-right" => (1, 0.5),
        "bottom-left" => (0, 1), "bottom-center" => (0.5, 1), "bottom-right" => (1, 1),
        _ => throw new FormatException("invalid background.position")
    };

    internal void Validate()
    {
        if (Image.Contains('\0')) throw new FormatException("background.image must be a local file path");
        if (!(Opacity is >= 0 and <= 1)) throw new FormatException("background.opacity must be between 0 and 1");
        _ = Mode;
        _ = Anchor;
    }

    internal BackgroundSettings Resolve(string configFile)
    {
        Validate();
        if (Image.Length == 0 || Path.IsPathFullyQualified(Image)) return this;
        var path = Image.StartsWith("~/", StringComparison.Ordinal)
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), Image[2..])
            : Path.Combine(Path.GetDirectoryName(configFile)!, Image);
        return this with { Image = Path.GetFullPath(path) };
    }
}
