using Nagi.Configuration;

namespace Nagi.Tests;

public class ScrollEasingTests
{
    [Test]
    public async Task DefaultIsQuadOut()
    {
        await Assert.That(ScrollEasing.Parse("quad-out")).IsEqualTo(default(ScrollEasing));
        await Assert.That(default(ScrollEasing).Progress(0.5)).IsEqualTo(0.75);
    }

    [Test]
    [Arguments("linear", 0.25, 0.5, 0.75)]
    [Arguments("ease", 0.408510591, 0.802403388, 0.960458978)]
    [Arguments("ease-in", 0.093464651, 0.315356813, 0.621861869)]
    [Arguments("ease-out", 0.378138131, 0.684643187, 0.906535349)]
    [Arguments("ease-in-out", 0.129161931, 0.5, 0.870838069)]
    [Arguments("quad-in", 0.0625, 0.25, 0.5625)]
    [Arguments("quad-out", 0.4375, 0.75, 0.9375)]
    [Arguments("quad-in-out", 0.125, 0.5, 0.875)]
    [Arguments("cubic-in", 0.015625, 0.125, 0.421875)]
    [Arguments("cubic-out", 0.578125, 0.875, 0.984375)]
    [Arguments("cubic-in-out", 0.0625, 0.5, 0.9375)]
    [Arguments("quart-in", 0.00390625, 0.0625, 0.31640625)]
    [Arguments("quart-out", 0.68359375, 0.9375, 0.99609375)]
    [Arguments("quart-in-out", 0.03125, 0.5, 0.96875)]
    [Arguments("quint-in", 0.0009765625, 0.03125, 0.2373046875)]
    [Arguments("quint-out", 0.7626953125, 0.96875, 0.9990234375)]
    [Arguments("quint-in-out", 0.015625, 0.5, 0.984375)]
    [Arguments("sine-in", 0.076120467, 0.292893219, 0.617316568)]
    [Arguments("sine-out", 0.382683432, 0.707106781, 0.923879533)]
    [Arguments("sine-in-out", 0.146446609, 0.5, 0.853553391)]
    [Arguments("expo-in", 0.004552155, 0.03030303, 0.17597198)]
    [Arguments("expo-out", 0.82402802, 0.96969697, 0.995447845)]
    [Arguments("expo-in-out", 0.015151515, 0.5, 0.984848485)]
    [Arguments("spring", 0.494100268, 0.84372084, 0.958850775)]
    public async Task PresetProgress(string name, double quarter, double half, double threeQuarters)
    {
        var easing = ScrollEasing.Parse(name);
        await Assert.That(easing.Name).IsEqualTo(name);
        await Assert.That(easing.ToLua()).IsEqualTo($"'{name}'");
        await Assert.That(easing.IsSpring).IsEqualTo(name == "spring");
        await Assert.That(easing.Progress(-0.1)).IsZero();
        await Assert.That(easing.Progress(0)).IsZero();
        await Assert.That(Math.Abs(easing.Progress(0.25) - quarter)).IsLessThan(1e-8);
        await Assert.That(Math.Abs(easing.Progress(0.50) - half)).IsLessThan(1e-8);
        await Assert.That(Math.Abs(easing.Progress(0.75) - threeQuarters)).IsLessThan(1e-8);
        if (easing.IsSpring)
        {
            await Assert.That(Math.Abs(easing.Progress(1) - 0.99)).IsLessThan(1e-12);
            await Assert.That(easing.Progress(1.5) is > 0.99 and < 1).IsTrue();
        }
        else
        {
            await Assert.That(easing.Progress(1)).IsEqualTo(1d);
            await Assert.That(easing.Progress(1.5)).IsEqualTo(1d);
        }
    }

    [Test]
    public async Task CustomBezierSolvesTimeCoordinate()
    {
        var curve = ScrollEasing.Bezier(0.22, 1, 0.36, 1);
        await Assert.That(curve.Name).IsEqualTo("cubic-bezier");
        await Assert.That(curve.ToLua()).IsEqualTo("{0.22,1,0.36,1}");
        await Assert.That(curve.Progress(0)).IsZero();
        await Assert.That(Math.Abs(curve.Progress(0.5) - 0.961382548)).IsLessThan(1e-8);
        await Assert.That(curve.Progress(1)).IsEqualTo(1d);
        await Assert.That(ScrollEasing.Bezier(1, 0, 0, 1).Progress(0.5)).IsEqualTo(0.5);
    }

    [Test]
    [Arguments("")]
    [Arguments("spring ")]
    [Arguments("Quad-Out")]
    [Arguments("cubic-bezier")]
    [Arguments("quad")]
    [Arguments("ease-out' .. 1 .. '")]
    public async Task UnknownNamesAreRejected(string name)
    {
        await Assert.That(() => ScrollEasing.Parse(name)).Throws<FormatException>();
    }

    [Test]
    [Arguments(double.NaN, 0d, 0d, 0d)]
    [Arguments(0d, double.NegativeInfinity, 0d, 0d)]
    [Arguments(0d, 0d, 1.01, 0d)]
    [Arguments(0d, 0d, 0d, -0.01)]
    public async Task InvalidControlsAreRejected(double x1, double y1, double x2, double y2)
    {
        await Assert.That(() => ScrollEasing.Bezier(x1, y1, x2, y2)).Throws<FormatException>();
    }
}
