using Tomlyn.Serialization;

namespace Nagi.Configuration;

readonly record struct ScrollConfig
{
    [TomlPropertyName("easing")] public string? Easing { get; init; }
    [TomlPropertyName("bezier")] public double[]? Bezier { get; init; }
    [TomlPropertyName("duration")] public double? Duration { get; init; }
    [TomlPropertyName("max_lines")] public int? MaxLines { get; init; }

    public ScrollSettings Resolve()
    {
        var easing = (Easing, Bezier) switch
        {
            (null, null) => default,
            ({ } name, null) => ScrollEasing.Parse(name),
            (null, [var x1, var y1, var x2, var y2]) => ScrollEasing.Bezier(x1, y1, x2, y2),
            _ => throw new FormatException("Use either scroll.easing or four scroll.bezier coordinates")
        };
        return new ScrollSettings(easing, Duration, MaxLines).Validate();
    }
}

readonly record struct ScrollSettings(ScrollEasing Easing, double? Duration, int? MaxLines)
{
    public ScrollSettings Validate()
    {
        if (Duration is double seconds && !(seconds is >= 0 and <= 10))
            throw new FormatException("scroll.duration must be between 0 and 10 seconds");
        if (MaxLines < 0)
            throw new FormatException("scroll.max_lines must be a non-negative integer");
        return this;
    }

    public int Milliseconds(double rows, bool trackpad) => Duration is double seconds
        ? (int)Math.Ceiling(seconds * 1000)
        : trackpad ? 58 : Math.Min(155, 80 + (int)Math.Abs(rows) * 5);
}
