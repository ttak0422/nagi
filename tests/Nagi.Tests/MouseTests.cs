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
}
