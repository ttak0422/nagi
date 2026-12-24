using MessagePack;
using Nagi.Neovim;

namespace Nagi.Tests;

public class MouseTests
{
    [Test]
    public async Task ResolveWindowCoordinatesFromPresentedLayout()
    {
        var layout = new MouseLayout();
        var split = new WindowGrid(2) { Left = 10, Top = 2, Columns = 21, Rows = 10, Scale = 2 };
        split.Resize(10, 5);
        var popup = new WindowGrid(3) { Left = 11, Top = 3, Columns = 5, Rows = 3, Scale = 0.5 };
        popup.Resize(10, 6);
        layout.Publish([split, popup]);
        await Assert.That(layout.Locate(12.75, 4.5)).IsEqualTo(new MouseCell(3, 3, 3));
        popup.MouseEnabled = false;
        await Assert.That(layout.Locate(12.75, 4.5)).IsEqualTo(new MouseCell(3, 3, 3));
        layout.Publish([split, popup]);
        await Assert.That(layout.Locate(12.75, 4.5)).IsEqualTo(new MouseCell(2, 1, 1));
        await Assert.That(layout.Locate(30.9, 2)).IsEqualTo(new MouseCell(2, 0, 9));
        await Assert.That(layout.Locate(31, 2)).IsEqualTo(new MouseCell(0, 2, 31));
        layout.Publish([]);
        await Assert.That(layout.Locate(12.75, 4.5)).IsEqualTo(new MouseCell(0, 4, 12));
    }

    [Test]
    public async Task PreviewSlicesFollowThePresentedGridAndStayDistinctFromTags()
    {
        var layout = new MouseLayout();
        var split = new WindowGrid(2) { Window = 1001, Columns = 30, Rows = 4, Scale = 2 };
        split.Resize(15, 2);
        var styles = new Dictionary<int, Style>
        {
            [1] = new() { Decoration = 16 },
            [2] = new() { Decoration = 16, Reverse = true },
            [3] = new() { Decoration = 17 }, // inline SVG
            [4] = new() { Decoration = (5 << 7) | 64 },
        };
        WriteLine(split, styles, 0, ("42:0", 1));
        WriteLine(split, styles, 1, ("4", 1), ("2:1:3  ", 2), ("#", 0), ("7   ", 1), ("s", 3), ("T", 4));
        split.UpdateHits(styles);
        layout.Publish([split]);
        layout.Locate(0, 0, out var clipped);
        layout.Locate(14.5, 2, out var slice);
        layout.Locate(16, 2, out var gap);
        layout.Locate(20, 2, out var inline);
        layout.Locate(26, 2, out var svg);
        layout.Locate(28, 2, out var tag);
        await Assert.That(clipped).IsEqualTo(default(WindowGrid.Hit));
        await Assert.That(slice.Preview).IsEqualTo(42);
        await Assert.That(gap).IsEqualTo(default(WindowGrid.Hit));
        await Assert.That(inline.Preview).IsEqualTo(7);
        await Assert.That(svg).IsEqualTo(default(WindowGrid.Hit));
        await Assert.That(tag.Tag).IsEqualTo(5);
        await Assert.That(layout.PreviewAt(1001, 1, 7)).IsEqualTo(42);
        await Assert.That(layout.PreviewAt(1001, 1, 8)).IsEqualTo(0);
        await Assert.That(layout.PreviewAt(1001, 1, 10)).IsEqualTo(7);
        await Assert.That(layout.PreviewAt(1001, 1, 14)).IsEqualTo(0);
        await Assert.That(layout.PreviewAt(1002, 1, 7)).IsEqualTo(0);

        split.Scroll(0, 2, 0, 15, 1);
        split.UpdateHits(styles);
        layout.Locate(14.5, 2, out var previous);
        layout.Publish([split]);
        layout.Locate(14.5, 2, out var cleared);
        layout.Locate(14.5, 0, out var shifted);
        await Assert.That(previous).IsEqualTo(slice);
        await Assert.That(cleared).IsEqualTo(default(WindowGrid.Hit));
        await Assert.That(shifted.Preview).IsEqualTo(42);
        await Assert.That(layout.PreviewAt(1001, 1, 7)).IsEqualTo(0);
        await Assert.That(layout.PreviewAt(1001, 0, 7)).IsEqualTo(42);
    }

    static void WriteLine(WindowGrid split, Dictionary<int, Style> styles, int row, params (string Text, int Style)[] runs)
    {
        using var writer = new MessagePackWriter();
        writer.WriteInt32(row); writer.WriteInt32(0);
        writer.WriteArrayHeader(runs.Sum(run => run.Text.Length));
        foreach (var (text, style) in runs)
            foreach (char c in text)
            {
                writer.WriteArrayHeader(2); writer.WriteString(c.ToString()); writer.WriteInt32(style);
            }
        using var bytes = new MemoryStream();
        writer.WriteTo(bytes);
        var reader = new MessagePackReader(bytes.ToArray());
        try { split.Line(ref reader, [], styles); }
        finally { reader.Dispose(); }
    }
}
