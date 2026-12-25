using Nagi.Configuration;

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
    [Arguments(null, true)]
    [Arguments("[pdf]", true)]
    [Arguments("[pdf]\nscrollbars = true", true)]
    [Arguments("[pdf]\nscrollbars = false", false)]
    public async Task PdfScrollbars(string? text, bool visible)
    {
        var (settings, errors, _) = Load(text);
        await Assert.That(settings.PdfScrollbars).IsEqualTo(visible);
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
    [Arguments("[web]\npersistent = 'false'")]
    [Arguments("[pdf]\nscrollbars = 'false'")]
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
