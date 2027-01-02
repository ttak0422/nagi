using MessagePack;
using Nagi.Configuration;
using Nagi.Neovim;

namespace Nagi.Tests;

public class SettingsTests
{
    static (Settings Value, string Errors, string Path) Load(string? text)
    {
        var temp = Directory.CreateTempSubdirectory("nagi-settings-");
        try
        {
            var path = Path.Combine(temp.FullName, "config.toml");
            if (text is not null) File.WriteAllText(path, text);
            using var errors = new StringWriter();
            return (Settings.Load(path, errors), errors.ToString(), path);
        }
        finally { temp.Delete(recursive: true); }
    }

    [Test]
    [Arguments(null, false)]
    [Arguments("", false)]
    [Arguments("# defaults", false)]
    [Arguments("Frame = 'none'", false)]
    [Arguments("future = 1\nframe = 'none'", true)]
    [Arguments("frame = 'full'", false)]
    [Arguments("frame = \"none\" # borderless", true)]
    public async Task Frame(string? text, bool borderless)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(settings.Frame).IsEqualTo(borderless ? WindowFrame.None : WindowFrame.Full);
        await Assert.That(errors).IsEmpty();
    }

    [Test]
    public async Task ScrollSettingsAreOptionalAndUseSeconds()
    {
        var original = Load(null).Value.Scroll;
        await Assert.That(original.Easing.Name).IsEqualTo("quad-out");
        await Assert.That(original.Milliseconds(14, false)).IsEqualTo(150);
        await Assert.That(original.Milliseconds(14, true)).IsEqualTo(58);
        var (settings, errors, _) = Load("[scroll]\neasing = 'spring'\nduration = 0.125\nmax_lines = 3");
        await Assert.That(errors).IsEmpty();
        await Assert.That(settings.Scroll.Easing.IsSpring).IsTrue();
        await Assert.That(settings.Scroll.MaxLines).IsEqualTo(3);
        await Assert.That(settings.Scroll.Milliseconds(14, true)).IsEqualTo(125);
        await Assert.That(settings.OptionsLua()).Contains("scroll_duration=0.125");
        var custom = Load("[scroll]\nbezier = [0.22, 1, 0.36, 1]\nduration = 0");
        await Assert.That(custom.Errors).IsEmpty();
        await Assert.That(custom.Value.Scroll.Easing.ToLua()).IsEqualTo("{0.22,1,0.36,1}");
        await Assert.That(custom.Value.Scroll.Milliseconds(1, false)).IsZero();
    }

    [Test]
    [Arguments("easing = 'missing'")]
    [Arguments("easing = 'linear'\nbezier = [0, 0, 1, 1]")]
    [Arguments("bezier = [0, 1, 1]")]
    [Arguments("bezier = [0, 1, 2, 1]")]
    [Arguments("duration = nan")]
    [Arguments("duration = -0.1")]
    [Arguments("duration = 11")]
    [Arguments("max_lines = -1")]
    public async Task InvalidScrollSettingsUseTheUsualConfigFallback(string text)
    {
        var (s, errors, path) = Load("[scroll]\n" + text);
        await Assert.That(s.Scroll).IsEqualTo(default(ScrollSettings));
        await Assert.That(errors).Contains(path);
    }

    [Test]
    [Arguments(null)]
    [Arguments("[scroll]\neasing = 'spring'\n[cursor]")]
    [Arguments("[cursor]\nsmear = true\nduration = 0.12\neasing = 'scroll'")]
    public async Task CursorFollowsScrollByDefault(string? text)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(errors).IsEmpty();
        await Assert.That(settings.Cursor).IsEqualTo(default(CursorSettings));
        await Assert.That(settings.Cursor.Smear).IsTrue();
        await Assert.That(settings.Cursor.Duration).IsEqualTo(0.12);
        await Assert.That(settings.Cursor.Easing).IsNull();
        await Assert.That(settings.OptionsLua()).Contains("cursor_easing='scroll'");
    }

    [Test]
    public async Task CursorOverridesUseTheScrollCurvesIndependently()
    {
        var (settings, errors, _) = Load("""
            [scroll]
            easing = 'linear'
            [cursor]
            smear = false
            easing = 'spring'
            duration = 0.25
            """);
        await Assert.That(errors).IsEmpty();
        await Assert.That(settings.Scroll.Easing.Name).IsEqualTo("linear");
        await Assert.That(settings.Cursor.Smear).IsFalse();
        await Assert.That(settings.Cursor.Duration).IsEqualTo(0.25);
        await Assert.That(settings.Cursor.Easing).IsEqualTo(ScrollEasing.Parse("spring"));
        var options = settings.OptionsLua();
        await Assert.That(options).Contains("cursor_smear=false");
        await Assert.That(options).Contains("cursor_duration=0.25");
        await Assert.That(options).Contains("cursor_easing='spring'");
        var custom = Load("[cursor]\nbezier = [0.22, 1, 0.36, 1]\nduration = 0");
        await Assert.That(custom.Errors).IsEmpty();
        await Assert.That(custom.Value.Cursor.Duration).IsZero();
        await Assert.That(custom.Value.OptionsLua()).Contains("cursor_easing={0.22,1,0.36,1}");
    }

    static bool? SetOption(UiEvents events, string name, string value)
    {
        var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson(
            $$"""["nagi_set_option",["{{name}}",{{value}}]]"""));
        try
        {
            reader.ReadArrayHeader();
            return events.Request(ref reader);
        }
        finally { reader.Dispose(); }
    }

    [Test]
    public async Task LiveCursorOptionsValidateBeforeUpdatingTheGrid()
    {
        var grid = new Grid((_, _) => { });
        using var graphics = grid.Graphics;
        var events = new UiEvents(grid, false);
        bool? Set(string name, string value) => SetOption(events, name, value);

        await Assert.That(Set("cursor_smear", "false")).IsTrue();
        await Assert.That(Set("cursor_duration", "10")).IsTrue();
        await Assert.That(Set("cursor_easing", "[0.22,1,0.36,1]")).IsTrue();
        var before = grid.CursorSettings;
        await Assert.That(before.Smear).IsFalse();
        await Assert.That(before.Duration).IsEqualTo(10d);
        await Assert.That(before.Easing).IsEqualTo(ScrollEasing.Bezier(0.22, 1, 0.36, 1));
        await Assert.That(Set("cursor_smear", "1")).IsFalse();
        await Assert.That(Set("cursor_duration", "-1")).IsFalse();
        await Assert.That(Set("cursor_duration", "10.1")).IsFalse();
        await Assert.That(Set("cursor_duration", "\"auto\"")).IsFalse();
        await Assert.That(Set("cursor_easing", "\"missing\"")).IsFalse();
        await Assert.That(Set("cursor_easing", "[0,1,2,1]")).IsFalse();
        await Assert.That(Set("cursor_easing", "[0,1,1]")).IsFalse();
        await Assert.That(grid.CursorSettings).IsEqualTo(before);
        await Assert.That(Set("cursor_easing", "\"quad-out\"")).IsTrue();
        await Assert.That(grid.CursorSettings.Easing).IsEqualTo(ScrollEasing.Parse("quad-out"));
        await Assert.That(Set("cursor_easing", "\"scroll\"")).IsTrue();
        await Assert.That(grid.CursorSettings.Easing).IsNull();
        await Assert.That(grid.Scroll).IsEqualTo(default(ScrollSettings));
    }

    [Test]
    [Arguments(null)]
    [Arguments("[background]")]
    public async Task BackgroundRequiresAnImage(string? text)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(errors).IsEmpty();
        await Assert.That(settings.Background.Visible).IsFalse();
        await Assert.That(settings.Background.Opacity).IsEqualTo(0.15);
        await Assert.That(settings.Background.Mode).IsEqualTo(BackgroundFit.Cover);
        await Assert.That(settings.Background.Anchor).IsEqualTo((0.5, 0.5));
    }

    [Test]
    public async Task BackgroundUsesTheConfigDirectoryAndKeepsPathsOutOfLua()
    {
        var (settings, errors, path) = Load("""
            [background]
            image = "背景 'wall'.jpg"
            opacity = 0.25
            fit = 'contain'
            position = 'bottom-left'
            """);
        await Assert.That(errors).IsEmpty();
        var bg = settings.Background;
        await Assert.That(bg.Image).IsEqualTo(Path.Combine(Path.GetDirectoryName(path)!, "背景 'wall'.jpg"));
        await Assert.That(bg.Visible).IsTrue();
        await Assert.That(bg.Mode).IsEqualTo(BackgroundFit.Contain);
        await Assert.That(bg.Anchor).IsEqualTo((0d, 1d));
        var lua = settings.OptionsLua();
        await Assert.That(lua).DoesNotContain("wall");
        await Assert.That(lua).Contains("background_opacity=0.25");
        await Assert.That(lua).Contains("background_fit='contain'");
        await Assert.That(lua).Contains("background_position='bottom-left'");
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var hidden = Load("[background]\nimage = '~/Pictures/a.png'\nopacity = 0").Value.Background;
        await Assert.That(hidden.Image).IsEqualTo(Path.Combine(home, "Pictures/a.png"));
        await Assert.That(hidden.Visible).IsFalse();
    }

    [Test]
    public async Task LiveBackgroundSettingsValidateBeforeUpdatingTheGrid()
    {
        var grid = new Grid((_, _) => { });
        using var graphics = grid.Graphics;
        var events = new UiEvents(grid, false);
        bool? Set(string name, string value) => SetOption(events, name, value);
        await Assert.That(Set("background_opacity", "1")).IsTrue();
        await Assert.That(Set("background_fit", "\"none\"")).IsTrue();
        await Assert.That(Set("background_position", "\"top-right\"")).IsTrue();
        var before = grid.Wallpaper;
        await Assert.That(before.Opacity).IsEqualTo(1);
        await Assert.That(before.Mode).IsEqualTo(BackgroundFit.None);
        await Assert.That(before.Anchor).IsEqualTo((1d, 0d));
        await Assert.That(Set("background_opacity", "-0.1")).IsFalse();
        await Assert.That(Set("background_opacity", "1.1")).IsFalse();
        await Assert.That(Set("background_opacity", "\"0.1\"")).IsFalse();
        await Assert.That(Set("background_fit", "\"unknown\"")).IsFalse();
        await Assert.That(Set("background_position", "\"left-top\"")).IsFalse();
        await Assert.That(Set("background_image", "1234")).IsFalse();
        await Assert.That(Set("background_image", "\"https://example.test/image.png\"")).IsFalse();
        await Assert.That(grid.Wallpaper).IsEqualTo(before);
    }

    [Test]
    [Arguments(null)]
    [Arguments("[effects.crt]")]
    public async Task CrtDefaultsAreOptIn(string? text)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(errors).IsEmpty();
        var crt = settings.Crt;
        await Assert.That(crt.Enabled).IsFalse();
        await Assert.That(crt.Padding).IsEqualTo(default(WindowPadding));
        await Assert.That(crt.Color).IsEqualTo(0x0ccc68);
        await Assert.That(crt.Background).IsEqualTo(0x08150e);
        await Assert.That((crt.Bloom, crt.BurnIn, crt.Curvature)).IsEqualTo((0.48, 0.6, 0.2));
        await Assert.That((crt.Scanlines, crt.Noise, crt.Flickering, crt.Jitter)).IsEqualTo((0d, 0d, 0d, 0d));
        await Assert.That((crt.Vignette, crt.RgbShift, crt.Chroma)).IsEqualTo((0d, 0d, 0d));
        var options = settings.OptionsLua();
        await Assert.That(options).Contains("crt_padding={top=0,bottom=0,right=0,left=0}");
        await Assert.That(options).Contains("crt_color='#0ccc68'");
        await Assert.That(options).Contains("crt_background='#08150e'");
        await Assert.That(options).Contains("crt_bloom=0.48");
        await Assert.That(options).Contains("crt_chroma=0,");
    }

    [Test]
    public async Task CrtPaddingIsIndependentOfWindowPadding()
    {
        var (settings, errors, _) = Load("""
            [window_padding]
            top = 12
            left = 8
            [effects.crt]
            enabled = true
            [effects.crt.padding]
            bottom = 2
            right = 4
            """);
        await Assert.That(errors).IsEmpty();
        var crt = settings.Crt;
        await Assert.That(crt.ResolvePadding(settings.WindowPadding)).IsEqualTo(new WindowPadding { Bottom = 2, Right = 4 });
        await Assert.That((crt with { Enabled = false }).ResolvePadding(settings.WindowPadding)).IsEqualTo(settings.WindowPadding);
        var options = settings.OptionsLua();
        await Assert.That(options).Contains("crt_padding={top=0,bottom=2,right=4,left=0}");
        await Assert.That(options).Contains("window_padding={top=12,bottom=0,right=0,left=8}");
    }

    [Test]
    public async Task CrtOverridesAreTheLuaStartupValues()
    {
        var (settings, errors, _) = Load("""
            [effects.crt]
            enabled = true
            color = "#FF8100"
            background = "#1A0C00"
            bloom = 0
            burn_in = 1
            scanlines = 0.35
            vignette = 0.45
            rgb_shift = 1
            chroma = 0.75
            """);
        await Assert.That(errors).IsEmpty();
        await Assert.That(settings.Crt).IsEqualTo(CrtSettings.Default with
        {
            Enabled = true, Color = 0xff8100, Background = 0x1a0c00, Bloom = 0, BurnIn = 1,
            Scanlines = 0.35, Vignette = 0.45, RgbShift = 1, Chroma = 0.75
        });
        var options = settings.OptionsLua();
        await Assert.That(options).Contains("crt_enabled=true");
        await Assert.That(options).Contains("crt_color='#ff8100'");
        await Assert.That(options).Contains("crt_background='#1a0c00'");
        await Assert.That(options).Contains("crt_burn_in=1");
        await Assert.That(options).Contains("crt_scanlines=0.35");
        await Assert.That(options).Contains("crt_vignette=0.45");
        await Assert.That(options).Contains("crt_rgb_shift=1");
        await Assert.That(options).Contains("crt_chroma=0.75");
    }

    [Test]
    public async Task LiveCrtOptionsValidateBeforeUpdatingTheGrid()
    {
        var grid = new Grid((_, _) => { });
        using var graphics = grid.Graphics;
        var events = new UiEvents(grid, false);
        bool? Set(string name, string value) => SetOption(events, name, value);

        await Assert.That(Set("crt_enabled", "true")).IsTrue();
        await Assert.That(Set("crt_color", "\"#0Ad8Cc\"")).IsTrue();
        await Assert.That(Set("crt_background", "\"#000000\"")).IsTrue();
        await Assert.That(Set("crt_curvature", "0")).IsTrue();
        await Assert.That(Set("crt_noise", "0.25")).IsTrue();
        await Assert.That(Set("crt_flickering", "0.5")).IsTrue();
        await Assert.That(Set("crt_jitter", "1")).IsTrue();
        await Assert.That(Set("crt_vignette", "1")).IsTrue();
        await Assert.That(Set("crt_rgb_shift", "0.125")).IsTrue();
        await Assert.That(Set("crt_chroma", "1")).IsTrue();
        var before = grid.Crt;
        await Assert.That(before).IsEqualTo(CrtSettings.Default with
        {
            Enabled = true, Color = 0x0ad8cc, Background = 0, Curvature = 0, Noise = 0.25, Flickering = 0.5, Jitter = 1,
            Vignette = 1, RgbShift = 0.125, Chroma = 1
        });
        await Assert.That(Set("crt_enabled", "1")).IsFalse();
        await Assert.That(Set("crt_padding", "[1,2,3]")).IsFalse();
        await Assert.That(Set("crt_padding", "[1,2,3,-1]")).IsFalse();
        await Assert.That(Set("crt_padding", "[1,2.5,3,4]")).IsFalse();
        await Assert.That(Set("crt_color", "\"#abcd\"")).IsFalse();
        await Assert.That(Set("crt_color", "42")).IsFalse();
        await Assert.That(Set("crt_background", "\"#00xx00\"")).IsFalse();
        await Assert.That(Set("crt_background", "42")).IsFalse();
        await Assert.That(Set("crt_burn_in", "-0.1")).IsFalse();
        await Assert.That(Set("crt_bloom", "1.1")).IsFalse();
        await Assert.That(Set("crt_scanlines", "\"0.2\"")).IsFalse();
        await Assert.That(Set("crt_vignette", "-0.1")).IsFalse();
        await Assert.That(Set("crt_rgb_shift", "1.1")).IsFalse();
        await Assert.That(Set("crt_chroma", "-0.01")).IsFalse();
        await Assert.That(Set("crt_chroma", "1.01")).IsFalse();
        await Assert.That(Set("crt_chroma", "\"0.5\"")).IsFalse();
        await Assert.That(grid.Crt).IsEqualTo(before);
        await Assert.That(Set("crt_chroma", "0")).IsTrue();
        await Assert.That(grid.Crt).IsEqualTo(before with { Chroma = 0 });
    }

    [Test]
    public async Task MissingSidesDefaultToZero()
    {
        var (settings, errors, _) = Load("frame = 'none'\n[window_padding]\ntop = 5\nright = 7");
        await Assert.That(settings.Frame).IsEqualTo(WindowFrame.None);
        await Assert.That(settings.WindowPadding).IsEqualTo(new WindowPadding { Top = 5, Right = 7 });
        await Assert.That(errors).IsEmpty();
    }

    [Test]
    [Arguments(null)]
    [Arguments("")]
    [Arguments("[markdown.heading_scale]")]
    public async Task DefaultHeadingScales(string? text)
    {
        var (settings, errors, _) = Load(text);
        var s = settings.HeadingScale;
        await Assert.That((s.H1, s.H2, s.H3, s.H4, s.H5, s.H6)).IsEqualTo((1.45, 1.30, 1.15, 1.05, 1.00, 1.00));
        await Assert.That(errors).IsEmpty();
    }

    [Test]
    [Arguments(null, false, false)]
    [Arguments("[markdown]\nauto = false\noptimize_size = false", false, false)]
    [Arguments("[markdown]\nauto = true", true, false)]
    [Arguments("[markdown]\noptimize_size = true", false, true)]
    [Arguments("[markdown]\nauto = true\noptimize_size = true", true, true)]
    [Arguments("[markdown]\nauto = true\noptimize_scroll = true\noptimize_size = true", true, true)]
    public async Task MarkdownOptionsAreIndependent(string? text, bool auto, bool optimizeSize)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(settings.Markdown.Auto).IsEqualTo(auto);
        await Assert.That(settings.Markdown.OptimizeSize).IsEqualTo(optimizeSize);
        await Assert.That(errors).IsEmpty();
    }

    [Test]
    [Arguments(null, true)]
    [Arguments("", true)]
    [Arguments("[web]", true)]
    [Arguments("[web]\npersistent = true", true)]
    [Arguments("[web]\npersistent = false", false)]
    public async Task WebPersistence(string? text, bool persistent)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(settings.PersistentWeb).IsEqualTo(persistent);
        await Assert.That(errors).IsEmpty();
    }

    [Test]
    [Arguments(null, true, true)]
    [Arguments("[pdf]", true, true)]
    [Arguments("[pdf]\nscrollbars = true\ncursor = true", true, true)]
    [Arguments("[pdf]\nscrollbars = false", false, true)]
    [Arguments("[pdf]\ncursor = false", true, false)]
    [Arguments("[pdf]\nscrollbars = false\ncursor = false", false, false)]
    public async Task PdfScrollbarsAndCursorAreIndependent(string? text, bool scrollbars, bool cursor)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(settings.PdfScrollbars).IsEqualTo(scrollbars);
        await Assert.That(settings.PdfCursor).IsEqualTo(cursor);
        await Assert.That(settings.OptionsLua()).Contains(cursor ? "pdf_cursor=true" : "pdf_cursor=false");
        await Assert.That(errors).IsEmpty();
    }

    [Test]
    public async Task RemoteImagesDefaultToAutomatic()
    {
        await Assert.That(Load(null).Value.RemoteImages).IsTrue();
        await Assert.That(Load("[markdown]\nremote_images = false").Value.RemoteImages).IsFalse();
        await Assert.That(Load("[markdown]\nremote_images = true").Value.RemoteImages).IsTrue();
    }

    [Test]
    public async Task OverrideSelectedHeadingScales()
    {
        var (settings, errors, _) = Load("[markdown.heading_scale]\nh1 = 1.75\nh3 = 1");
        await Assert.That(errors).IsEmpty();
        await Assert.That(settings.HeadingScale).IsEqualTo(new HeadingScale { H1 = 1.75, H3 = 1 });
    }

    [Test]
    public async Task MermaidStylesAreOptionalAndIndependent()
    {
        var (settings, errors, _) = Load("[markdown.mermaid.dark]\ncss = '.pele { --pele-line: #abcdff; }'");
        var diagram = settings.Markdown.Mermaid;
        await Assert.That(errors).IsEmpty();
        await Assert.That(diagram.Css).IsNull();
        await Assert.That(diagram.Light.Css).IsNull();
        await Assert.That(diagram.Dark.Css).IsEqualTo(".pele { --pele-line: #abcdff; }");
    }

    [Test]
    public async Task CodeColorsAllowPartialOverrides()
    {
        var (settings, errors, _) = Load("""
            [markdown.code]
            background = "#001122"
            tab_foreground = "#DfA812"
            [markdown.code.dark]
            background = "#111111"
            [markdown.code.light]
            tab_background = "#000000"
            """);
        await Assert.That(errors).IsEmpty();
        var code = settings.Markdown.Code!;
        await Assert.That(code.Background).IsEqualTo("#001122");
        await Assert.That(code.TabForeground).IsEqualTo("#DfA812");
        await Assert.That(code.Dark!.Background).IsEqualTo("#111111");
        await Assert.That(code.Light!.TabBackground).IsEqualTo("#000000");
        await Assert.That(code.Light.Background).IsNull();
    }

    [Test]
    [Arguments("[background]\nimage = 42")]
    [Arguments("[background]\nopacity = '0.5'")]
    [Arguments("[background]\nopacity = nan")]
    [Arguments("[background]\nopacity = inf")]
    [Arguments("[background]\nopacity = -0.01")]
    [Arguments("[background]\nopacity = 1.01")]
    [Arguments("[background]\nfit = 'missing'")]
    [Arguments("[background]\nposition = 'middle'")]
    [Arguments("[effects.crt]\nenabled = 1")]
    [Arguments("[effects.crt.padding]\nleft = -1")]
    [Arguments("[effects.crt.padding]\ntop = '5'")]
    [Arguments("[effects.crt.padding]\nright = 1.5")]
    [Arguments("[effects.crt]\ncolor = '00cc66'")]
    [Arguments("[effects.crt]\ncolor = '#00ccx6'")]
    [Arguments("[effects.crt]\ncolor = 123456")]
    [Arguments("[effects.crt]\nbackground = '#abc'")]
    [Arguments("[effects.crt]\nbackground = '#12345g'")]
    [Arguments("[effects.crt]\nbackground = 0")]
    [Arguments("[effects.crt]\nbloom = nan")]
    [Arguments("[effects.crt]\nburn_in = -0.1")]
    [Arguments("[effects.crt]\ncurvature = 1.1")]
    [Arguments("[effects.crt]\nscanlines = inf")]
    [Arguments("[effects.crt]\nnoise = -1")]
    [Arguments("[effects.crt]\nflickering = 2")]
    [Arguments("[effects.crt]\njitter = '0.3'")]
    [Arguments("[effects.crt]\nvignette = 1.01")]
    [Arguments("[effects.crt]\nrgb_shift = -0.01")]
    [Arguments("[effects.crt]\nchroma = 1.01")]
    [Arguments("[effects.crt]\nchroma = nan")]
    [Arguments("[cursor]\nsmear = 'false'")]
    [Arguments("[cursor]\nduration = -0.1")]
    [Arguments("[cursor]\nduration = 10.1")]
    [Arguments("[cursor]\nduration = inf")]
    [Arguments("[cursor]\nduration = nan")]
    [Arguments("[cursor]\neasing = 'unknown'")]
    [Arguments("[cursor]\neasing = 'scroll'\nbezier = [0, 0, 1, 1]")]
    [Arguments("[cursor]\nbezier = [0, 1, 1]")]
    [Arguments("[cursor]\nbezier = [0, 1, 2, 1]")]
    [Arguments("[web]\npersistent = 'false'")]
    [Arguments("[pdf]\nscrollbars = 'false'")]
    [Arguments("[pdf]\ncursor = 'false'")]
    [Arguments("[markdown]\noptimize_size = 'true'")]
    [Arguments("[markdown.code]\nbackground = 'red'")]
    [Arguments("[markdown.code.dark]\ntab_background = '#abc'")]
    [Arguments("[markdown.code.light]\ntab_foreground = '#fffffg'")]
    [Arguments("[markdown.code]\nbackground = 123456")]
    [Arguments("[markdown.mermaid]\ncss = false")]
    [Arguments("[markdown.mermaid.light]\ncss = 10")]
    [Arguments("[markdown.heading_scale]\nh1 = 0.0")]
    [Arguments("[markdown.heading_scale]\nh2 = -1.0")]
    [Arguments("[markdown.heading_scale]\nh3 = nan")]
    [Arguments("[markdown.heading_scale]\nh4 = inf")]
    [Arguments("[markdown.heading_scale]\nh6 = 0.0")]
    [Arguments("[markdown.heading_scale]\nh5 = '1.2'")]
    [Arguments("[window_padding]\nleft = -1")]
    [Arguments("[window_padding]\nleft = '5'")]
    [Arguments("[window_padding]\nleft = 1.5")]
    [Arguments("frame = none")]
    [Arguments("frame = 'invalid'")]
    [Arguments("frame = 'None'")]
    [Arguments("frame = false")]
    [Arguments("frame = 1")]
    [Arguments("frame = ['none']")]
    public async Task InvalidValuesWarnAndRestoreDefaults(string text)
    {
        var (settings, errors, path) = Load(text);
        await Assert.That(settings).IsEqualTo(default(Settings));
        await Assert.That(errors).Contains(path);
    }
}
