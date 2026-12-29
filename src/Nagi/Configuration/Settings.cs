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

    [TomlPropertyName("background")]
    public BackgroundSettings? Background { get; init; }

    [TomlPropertyName("scroll")]
    public ScrollConfig Scroll { get; init; }

    [TomlPropertyName("cursor")]
    public CursorConfig Cursor { get; init; }

    [TomlPropertyName("effects")]
    public EffectsSettings Effects { get; init; }

    [TomlPropertyName("web")]
    public WebSettings Web { get; init; }

    [TomlPropertyName("pdf")]
    public PdfSettings Pdf { get; init; }

    [TomlPropertyName("markdown")]
    public MarkdownSettings Markdown { get; init; }
}

readonly record struct WebSettings
{
    [TomlPropertyName("persistent")] public bool? Persistent { get; init; }
}

readonly record struct PdfSettings
{
    [TomlPropertyName("cursor")] public bool? Cursor { get; init; }
    [TomlPropertyName("scrollbars")] public bool? Scrollbars { get; init; }
}

readonly record struct MarkdownSettings
{
    [TomlPropertyName("auto")]
    public bool Auto { get; init; }

    [TomlPropertyName("optimize_size")]
    public bool OptimizeSize { get; init; }

    [TomlPropertyName("remote_images")]
    public bool? RemoteImages { get; init; }

    [TomlPropertyName("code")]
    public CodeTheme? Code { get; init; }

    [TomlPropertyName("mermaid")]
    public MermaidSettings Mermaid { get; init; }

    [TomlPropertyName("heading_scale")]
    public HeadingScale? HeadingScale { get; init; }
}

readonly record struct MermaidSettings
{
    [TomlPropertyName("css")] public string? Css { get; init; }
    [TomlPropertyName("dark")] public MermaidTheme Dark { get; init; }
    [TomlPropertyName("light")] public MermaidTheme Light { get; init; }
}

readonly record struct MermaidTheme
{
    [TomlPropertyName("css")] public string? Css { get; init; }
}

sealed record HeadingScale
{
    public static HeadingScale Default { get; } = new();

    [TomlPropertyName("h1")] public double H1 { get; init; } = 1.45;
    [TomlPropertyName("h2")] public double H2 { get; init; } = 1.30;
    [TomlPropertyName("h3")] public double H3 { get; init; } = 1.15;
    [TomlPropertyName("h4")] public double H4 { get; init; } = 1.05;
    [TomlPropertyName("h5")] public double H5 { get; init; } = 1.00;
    [TomlPropertyName("h6")] public double H6 { get; init; } = 1.00;

    internal void Validate()
    {
        static bool Valid(double value) => double.IsFinite(value) && value > 0;
        if (!Valid(H1) || !Valid(H2) || !Valid(H3) || !Valid(H4) || !Valid(H5) || !Valid(H6))
            throw new FormatException("markdown.heading_scale values must be positive finite numbers");
    }
}

readonly record struct WindowPadding
{
    [TomlPropertyName("top")] public int Top { get; init; }
    [TomlPropertyName("bottom")] public int Bottom { get; init; }
    [TomlPropertyName("right")] public int Right { get; init; }
    [TomlPropertyName("left")] public int Left { get; init; }

    internal void Validate(string name)
    {
        if (Top < 0 || Bottom < 0 || Right < 0 || Left < 0)
            throw new FormatException($"{name} values must be non-negative pixel counts");
    }

    internal string ToLua() => FormattableString.Invariant($"{{top={Top},bottom={Bottom},right={Right},left={Left}}}");
}

readonly record struct Settings(WindowFrame Frame, WindowPadding WindowPadding, MarkdownSettings Markdown,
    WebSettings Web, PdfSettings Pdf)
{
    public ScrollSettings Scroll { get; private init; }
    public CursorSettings Cursor { get; private init; }
    BackgroundSettings? ConfiguredBackground { get; init; }
    public BackgroundSettings Background => ConfiguredBackground ?? BackgroundSettings.Default;
    EffectsSettings Effects { get; init; }
    public CrtSettings Crt => Effects.Crt ?? CrtSettings.Default;
    public string? CodeColors { get; private init; }
    public bool PersistentWeb => Web.Persistent ?? true;
    public bool PdfCursor => Pdf.Cursor ?? true;
    public bool PdfScrollbars => Pdf.Scrollbars ?? true;
    public bool RemoteImages => Markdown.RemoteImages ?? true;
    public HeadingScale HeadingScale => Markdown.HeadingScale ?? HeadingScale.Default;

    // These are the startup values restored by assigning nil in nagi.g.
    internal string OptionsLua()
    {
        var h = HeadingScale;
        return FormattableString.Invariant($$"""
            {scroll_easing={{Scroll.Easing.ToLua()}}, scroll_duration={{Scroll.Duration?.ToString(System.Globalization.CultureInfo.InvariantCulture) ?? "'auto'"}},
             scroll_max_lines={{Scroll.MaxLines?.ToString(System.Globalization.CultureInfo.InvariantCulture) ?? "'auto'"}},
             cursor_smear={{(Cursor.Smear ? "true" : "false")}}, cursor_duration={{Cursor.Duration}},
             cursor_easing={{Cursor.Easing?.ToLua() ?? "'scroll'"}},
             background_image=vim.env.NAGI_BACKGROUND_IMAGE or '', background_opacity={{Background.Opacity}},
             background_fit='{{Background.Fit}}', background_position='{{Background.Position}}',
             crt_enabled={{(Crt.Enabled ? "true" : "false")}}, crt_color='{{Crt.HexColor}}', crt_background='{{Crt.HexBackground}}',
             crt_bloom={{Crt.Bloom}}, crt_burn_in={{Crt.BurnIn}}, crt_curvature={{Crt.Curvature}},
             crt_scanlines={{Crt.Scanlines}}, crt_noise={{Crt.Noise}}, crt_flickering={{Crt.Flickering}}, crt_jitter={{Crt.Jitter}},
             crt_vignette={{Crt.Vignette}}, crt_rgb_shift={{Crt.RgbShift}}, crt_chroma={{Crt.Chroma}},
             crt_padding={{Crt.Padding.ToLua()}}, window_padding={{WindowPadding.ToLua()}},
             markdown_heading_scale={h1={{h.H1}},h2={{h.H2}},h3={{h.H3}},h4={{h.H4}},h5={{h.H5}},h6={{h.H6}}},
             markdown_auto={{(Markdown.Auto ? "true" : "false")}}, web_persistent={{(PersistentWeb ? "true" : "false")}},
             pdf_cursor={{(PdfCursor ? "true" : "false")}}, pdf_scrollbars={{(PdfScrollbars ? "true" : "false")}}}
            """).ReplaceLineEndings(" ");
    }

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
            padding.Validate("window_padding");
            var markdown = config?.Markdown ?? default;
            markdown.HeadingScale?.Validate();
            config?.Effects.Crt?.Validate();
            return new(frame, padding, markdown, config?.Web ?? default, config?.Pdf ?? default)
            {
                Scroll = (config?.Scroll ?? default).Resolve(),
                Cursor = (config?.Cursor ?? default).Resolve(),
                ConfiguredBackground = config?.Background?.Resolve(path),
                Effects = config?.Effects ?? default,
                CodeColors = markdown.Code?.ToLua()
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
