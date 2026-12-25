namespace Nagi.Configuration;

readonly record struct ScrollEasing
{
    // (1 + x) exp(-x) = 0.01 at one animation duration.
    internal const double SpringFactor = 6.638352067993813;

    sealed record CubicBezier(double X1, double Y1, double X2, double Y2)
    {
        static double Coordinate(double t, double a, double b) =>
            3 * t * (1 - t) * ((1 - t) * a + t * b) + t * t * t;

        public double Evaluate(double time)
        {
            // CSS time is the x coordinate, not the curve parameter. Bisection
            // also works at a flat tangent, including x1 = 1 and x2 = 0.
            double low = 0, high = 1;
            for (int i = 0; i < 30; i++)
            {
                double t = (low + high) / 2;
                double x = Coordinate(t, X1, X2);
                if (x == time) return Coordinate(t, Y1, Y2);
                if (x < time) low = t;
                else high = t;
            }
            return Coordinate((low + high) / 2, Y1, Y2);
        }
    }

    static readonly Dictionary<string, ScrollEasing> Presets = CreatePresets();
    static readonly Func<double, double> QuadOut = Presets["quad-out"].function!;
    readonly string? name;
    readonly Func<double, double>? function;
    readonly CubicBezier? custom;

    ScrollEasing(string name, Func<double, double> function) => (this.name, this.function) = (name, function);
    ScrollEasing(CubicBezier custom) => this.custom = custom;

    public string Name => custom != null ? "cubic-bezier" : name ?? "quad-out";
    public bool IsSpring => name == "spring";

    static Dictionary<string, ScrollEasing> CreatePresets()
    {
        var result = new Dictionary<string, ScrollEasing>(StringComparer.Ordinal);
        void Add(string key, Func<double, double> f) => result.Add(key, new(key, f));
        void Family(string key, Func<double, double> f)
        {
            Add(key + "-in", f);
            Add(key + "-out", t => 1 - f(1 - t));
            Add(key + "-in-out", t => t <= 0.5 ? f(2 * t) / 2 : 1 - f(2 * (1 - t)) / 2);
        }

        Add("linear", t => t);
        Add("ease", new CubicBezier(0.25, 0.1, 0.25, 1).Evaluate);
        Add("ease-in", new CubicBezier(0.42, 0, 1, 1).Evaluate);
        Add("ease-out", new CubicBezier(0, 0, 0.58, 1).Evaluate);
        Add("ease-in-out", new CubicBezier(0.42, 0, 0.58, 1).Evaluate);
        Add("spring", t => 1 - (1 + SpringFactor * t) * Math.Exp(-SpringFactor * t));
        Family("quad", t => t * t);
        Family("cubic", t => t * t * t);
        Family("quart", t => t * t * t * t);
        Family("quint", t => t * t * t * t * t);
        Family("sine", t => 1 - Math.Cos(t * Math.PI / 2));
        Family("expo", t => double.Exp2M1(10 * t) / 1023);
        return result;
    }

    public static ScrollEasing? Resolve(string section, string? name, double[]? bezier) =>
        (name, bezier) switch
        {
            (null, null) => null,
            ("scroll", null) when section == "cursor" => null,
            ({ } preset, null) => Parse(preset),
            (null, [var x1, var y1, var x2, var y2]) => Bezier(x1, y1, x2, y2),
            _ => throw new FormatException($"Use either {section}.easing or four {section}.bezier coordinates")
        };

    public static ScrollEasing Parse(string name)
    {
        if (name == "quad-out") return default;
        if (name != null && Presets.TryGetValue(name, out var easing)) return easing;
        throw new FormatException("Unknown easing preset");
    }

    public static ScrollEasing Bezier(double x1, double y1, double x2, double y2)
    {
        static bool Valid(double value) => value is >= 0 and <= 1;
        if (!Valid(x1) || !Valid(y1) || !Valid(x2) || !Valid(y2))
            throw new FormatException("Bézier coordinates must be between 0 and 1");
        return new(new CubicBezier(x1, y1, x2, y2));
    }

    public string ToLua() => custom is { } c
        ? FormattableString.Invariant($"{{{c.X1:R},{c.Y1:R},{c.X2:R},{c.Y2:R}}}")
        : $"'{Name}'";

    public double Progress(double t)
    {
        if (t <= 0) return 0;
        if (t >= 1 && !IsSpring) return 1;
        if (custom != null) return custom.Evaluate(t);
        return (function ?? QuadOut)(t);
    }
}
