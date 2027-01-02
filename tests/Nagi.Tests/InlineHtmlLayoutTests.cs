using MessagePack;
using Nagi.Neovim;
using Nagi.Rendering;

namespace Nagi.Tests;

public class InlineHtmlLayoutTests : IDisposable
{
    readonly Grid grid;
    readonly InlineHtmlLayout layout = new();
    int changes;

    public InlineHtmlLayoutTests() => grid = new Grid((g, repaint) =>
    {
        if (repaint) g.Compose(16);
        if (layout.Update(g, repaint)) changes++;
    });

    public void Dispose() => grid.Graphics.Dispose();

    void Redraw(string events)
    {
        var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson($"[{events},[\"flush\",[]]]"));
        try { grid.Redraw(ref reader); }
        finally { reader.Dispose(); }
    }

    void Open() => Redraw("""
        ["grid_resize",[1,60,24],[2,12,6]],
        ["win_pos",[2,1001,2,5,18,9]],
        ["win_viewport",[2,1001,0,6,0,0,50,0]],
        ["hl_attr_define",[1,{},{},[{"hi_name":"NagiPreview"}]]],
        ["grid_line",
          [2,0,3,[["7",1],[":"],["2"],[":"],["9"],[" ",1,3]],false],
          [2,1,3,[["7",1],[":"],["3"],[":"],["9"],[" ",1,3]],false],
          [2,2,3,[["7",1],[":"],["4"],[":"],["9"],[" ",1,3]],false],
          [2,3,3,[["7",1],[":"],["5"],[":"],["9"],[" ",1,3]],false],
          [2,4,3,[["7",1],[":"],["6"],[":"],["9"],[" ",1,3]],false],
          [2,5,3,[["7",1],[":"],["7"],[":"],["9"],[" ",1,3]],false]]
        """);

    [Test]
    public async Task ScaledSplitClipsSlicesWithoutMovingTheFullFrame()
    {
        grid.SetFontSize(1001, 24);
        Open();
        Redraw("""["win_viewport_margins",[2,1001,1,1,1,1]]""");
        var frame = new InlineHtmlFrame(7, 9.5, -1, 12, 13.5, 3.5, 9.5);
        await Assert.That(layout.Frames.Length).IsEqualTo(1);
        await Assert.That(layout.Frames[0]).IsEqualTo(frame);
        int before = changes;
        Redraw("""["grid_cursor_goto",[2,2,1]]""");
        await Assert.That(changes).IsEqualTo(before);
        Redraw("""["grid_scroll",[2,0,6,0,12,1,0]]""");
        await Assert.That(layout.Frames[0]).IsEqualTo(frame with { Y = -2.5 });
        Redraw("""["win_hide",[2]]""");
        await Assert.That(layout.Frames.Length).IsZero();
        await Assert.That(changes).IsEqualTo(before + 2);
    }

    [Test]
    public async Task KeepOnlyTheLargestUninterruptedIntervalOfEachPreview()
    {
        Open();
        Redraw("""
            ["grid_line",[2,2,3,[["x",0,8]],false],[2,1,3,[["9",1],[" ",1,7]],false]]
            """);
        await Assert.That(layout.Frames.Length).IsEqualTo(2);
        await Assert.That(layout.Frames[0]).IsEqualTo(new InlineHtmlFrame(7, 8, 0, 8, 9, 5, 8));
        await Assert.That(layout.Frames[1]).IsEqualTo(new InlineHtmlFrame(9, 8, 3, 8, 1, 3, 4));
    }

    [Test]
    public async Task FallBackOnlyWhileAFloatingWindowOrMessageOverlapsVisibleSlices()
    {
        Open();
        Redraw("""
            ["grid_resize",[3,4,2]],
            ["win_float_pos",[3,1002,"NW",1,0,0,true,50,1,0,8]]
            """);
        await Assert.That(changes).IsEqualTo(1);
        Redraw("""["win_float_pos",[3,1002,"NW",1,0,0,true,50,1,1,8]]""");
        await Assert.That(layout.Frames.Length).IsZero();
        Redraw("""["win_hide",[3]],["grid_resize",[4,60,2]],["msg_set_pos",[4,7,false," ",0,3]]""");
        await Assert.That(changes).IsEqualTo(2);
        Redraw("""["msg_set_pos",[4,8,false," ",0,3]]""");
        await Assert.That(layout.Frames.Length).IsEqualTo(1);
    }

    [Test]
    public async Task SuppressLiveViewDuringScrollAndCrtEvenWithoutRepaintingCells()
    {
        Open();
        Redraw("""["win_viewport",[2,1001,1,7,0,0,50,1]]""");
        await Assert.That(layout.Frames.Length).IsZero();
        grid.SetScroll(grid.Scroll with { Duration = 0 });
        grid.Tick();
        await Assert.That(layout.Frames.Length).IsEqualTo(1);
        grid.SetCrt(grid.Crt with { Enabled = true });
        grid.Tick();
        await Assert.That(layout.Frames.Length).IsZero();
        grid.SetCrt(grid.Crt with { Enabled = false });
        grid.Tick();
        await Assert.That(layout.Frames.Length).IsEqualTo(1);
    }
}
