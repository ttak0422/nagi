using Tomlyn.Serialization;

namespace Nagi.Configuration;

readonly record struct EffectsSettings
{
    [TomlPropertyName("crt")] public CrtSettings? Crt { get; init; }
}

sealed record CrtSettings
{
    public static CrtSettings Default { get; } = new();

    [TomlPropertyName("enabled")] public bool Enabled { get; init; }
    [TomlPropertyName("padding")] public WindowPadding Padding { get; init; }
    [TomlPropertyName("bloom")] public double Bloom { get; init; } = 0.48;
    [TomlPropertyName("burn_in")] public double BurnIn { get; init; } = 0.6;
    [TomlPropertyName("curvature")] public double Curvature { get; init; } = 0.2;
    [TomlPropertyName("scanlines")] public double Scanlines { get; init; }
    [TomlPropertyName("noise")] public double Noise { get; init; }
    [TomlPropertyName("flickering")] public double Flickering { get; init; }
    [TomlPropertyName("jitter")] public double Jitter { get; init; }
    [TomlPropertyName("vignette")] public double Vignette { get; init; }
    [TomlPropertyName("rgb_shift")] public double RgbShift { get; init; }
    [TomlPropertyName("chroma")] public double Chroma { get; init; }

    [TomlIgnore] public int Color { get; init; } = 0x0ccc68;
    [TomlPropertyName("color")]
    public string HexColor
    {
        get => $"#{Color:x6}";
        init => Color = ParseColor("color", value);
    }

    [TomlIgnore] public int Background { get; init; } = 0x08150e;
    [TomlPropertyName("background")]
    public string HexBackground
    {
        get => $"#{Background:x6}";
        init => Background = ParseColor("background", value);
    }

    internal WindowPadding ResolvePadding(WindowPadding normal) => Enabled ? Padding : normal;

    static int ParseColor(string name, string value)
    {
        if (value is not { Length: 7 } || value[0] != '#' || value.AsSpan(1).ContainsAnyExcept("0123456789abcdefABCDEF"))
            throw new FormatException($"effects.crt.{name} must be a #RRGGBB color");
        return Convert.ToInt32(value[1..], 16);
    }

    internal void Validate()
    {
        static void Check(string name, double value)
        {
            if (!(value is >= 0 and <= 1))
                throw new FormatException($"effects.crt.{name} must be between 0 and 1");
        }

        Padding.Validate("effects.crt.padding");
        Check("bloom", Bloom);
        Check("burn_in", BurnIn);
        Check("curvature", Curvature);
        Check("scanlines", Scanlines);
        Check("noise", Noise);
        Check("flickering", Flickering);
        Check("jitter", Jitter);
        Check("vignette", Vignette);
        Check("rgb_shift", RgbShift);
        Check("chroma", Chroma);
    }
}
