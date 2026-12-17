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
    public async Task MissingSidesDefaultToZero()
    {
        var (settings, errors, _) = Load("frame = 'none'\n[window_padding]\ntop = 5\nright = 7");
        await Assert.That(settings.Frame).IsEqualTo(WindowFrame.None);
        await Assert.That(settings.WindowPadding).IsEqualTo(new WindowPadding { Top = 5, Right = 7 });
        await Assert.That(errors).IsEmpty();
    }

    [Test]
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
