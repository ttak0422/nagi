using Tomlyn.Serialization;

namespace Nagi.Configuration;

readonly record struct CursorConfig
{
    [TomlPropertyName("smear")] public bool? Smear { get; init; }
    [TomlPropertyName("duration")] public double? Duration { get; init; }
    [TomlPropertyName("easing")] public string? Easing { get; init; }
    [TomlPropertyName("bezier")] public double[]? Bezier { get; init; }

    public CursorSettings Resolve() => new()
    {
        Smear = Smear ?? true,
        Duration = Duration ?? CursorSettings.DefaultDuration,
        Easing = ScrollEasing.Resolve("cursor", Easing, Bezier)
    };
}

readonly record struct CursorSettings
{
    internal const double DefaultDuration = 0.12;
    // The zero-initialized record is also the missing-config fallback.
    readonly bool disabled;
    readonly double? duration;
    public bool Smear { get => !disabled; init => disabled = !value; }
    public double Duration
    {
        get => duration ?? DefaultDuration;
        init
        {
            if (!(value is >= 0 and <= 10))
                throw new FormatException("cursor.duration must be between 0 and 10 seconds");
            duration = value == DefaultDuration ? null : value;
        }
    }
    // Keep null until motion starts so changes to scroll easing take effect.
    public ScrollEasing? Easing { get; init; }
}
