using MessagePack;
using Nagi.Neovim;

namespace Nagi.Tests;

public class ViewportTests : IDisposable
{
    readonly Grid grid = new(g => { g.Compose(16); g.Mouse.Publish(g.VisibleLayers); });
    public void Dispose() => grid.Graphics.Dispose();

    void Redraw(string events)
    {
        var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson($"[{events}]"));
        try { grid.Redraw(ref reader); }
        finally { reader.Dispose(); }
    }

    WindowGrid Open()
    {
        Redraw("""
            ["grid_resize",[1,12,8],[2,4,5]],
            ["win_pos",[2,1001,0,0,4,5]],
            ["win_viewport_margins",[2,1001,1,0,0,0]],
            ["grid_line",[2,0,0,[["W"]],false],[2,1,0,[["A"]],false],[2,2,0,[["B"]],false],
              [2,3,0,[["C"]],false],[2,4,0,[["D"]],false]],
            ["win_viewport",[2,1001,0,4,0,0,20,2]],["flush",[]]
            """);
        return grid.Layers.Single();
    }

    const string Forward = """
        ["grid_scroll",[2,1,5,0,4,1,0]],
        ["grid_line",[2,4,0,[["E"]],false]],
        ["win_viewport",[2,1001,1,5,1,0,20,1]]
        """;

    [Test]
    public async Task MoveOnlyAtFlushAndKeepWinbarAndLogicalCellsInPlace()
    {
        var w = Open();
        await Assert.That(w.ScrollOffset).IsZero();
        Redraw(Forward);
        await Assert.That(w.ScrollOffset).IsZero();
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        Redraw("""["flush",[]]""");
        await Assert.That(w.ScrollOffset is > 0 and < 1).IsTrue();
        await Assert.That(w.Viewport.Row(0)[0].Text).IsEqualTo("A");
        await Assert.That(w.Viewport.Row(4)[0].Text).IsEqualTo("E");
        await Assert.That(grid[0][0].Text).IsEqualTo("W");
        await Assert.That(grid[1][0].Text).IsEqualTo("B");
        await Assert.That(grid.Mouse.Locate(0, 0.7).Row).IsZero();
        await Assert.That(grid.Mouse.Locate(0, 1.1).Outgoing).IsTrue();
        await Assert.That(grid.Mouse.Locate(0, 3.1).Row).IsEqualTo(2);
        await Assert.That(w.Viewport.Advance(Environment.TickCount64 + 500, null)).IsEqualTo(Timeout.Infinite);
        await Assert.That(w.ScrollOffset).IsZero();
    }

    [Test]
    public async Task RapidScrollRebasesFromTheVisiblePositionIncludingReversals()
    {
        var w = Open();
        Redraw(Forward + """,["flush",[]]""");
        Redraw("""
            ["grid_scroll",[2,1,5,0,4,1,0]],
            ["grid_line",[2,4,0,[["F"]],false]],
            ["win_viewport",[2,1001,2,6,2,0,20,1]],["flush",[]]
            """);
        await Assert.That(w.ScrollOffset is > 1 and < 2).IsTrue();
        await Assert.That(w.Viewport.Row(-1)[0].Text).IsEqualTo("A");
        await Assert.That(w.Viewport.Row(0)[0].Text).IsEqualTo("B");
        await Assert.That(w.Viewport.Row(1)[0].Text).IsEqualTo("C");
        Redraw("""
            ["grid_scroll",[2,1,5,0,4,-2,0]],
            ["grid_line",[2,1,0,[["A"]],false],[2,2,0,[["B"]],false]],
            ["win_viewport",[2,1001,0,4,0,0,20,-2]],["flush",[]]
            """);
        await Assert.That(w.ScrollOffset is > -1 and < 0).IsTrue();
        await Assert.That(w.Viewport.Row(5)[0].Text).IsEqualTo("E");
        await Assert.That(w.Viewport.Row(4)[0].Text).IsEqualTo("D");
    }

    [Test]
    public async Task DisplayRowsDoNotRequireGridScrollOrToplineChange()
    {
        var w = Open();
        Redraw("""
            ["grid_line",[2,1,0,[["V"]],false]],
            ["win_viewport",[2,1001,0,4,0,0,20,1]],["flush",[]]
            """);
        await Assert.That(w.ScrollOffset is > 0 and < 1).IsTrue();
        await Assert.That(w.Viewport.Row(0)[0].Text).IsEqualTo("A");
        await Assert.That(w.Viewport.Row(1)[0].Text).IsEqualTo("V");
        Redraw("""["grid_line",[2,3,0,[["X"]],false]],["flush",[]]""");
        await Assert.That(w.Viewport.Row(3)[0].Text).IsEqualTo("X");
        await Assert.That(w.Viewport.Row(0)[0].Text).IsEqualTo("A");
    }

    [Test]
    [Arguments("""["win_viewport",[2,1001,10,14,10,0,20,9]]""")]
    [Arguments("""["win_viewport",[2,1001,2,6,2,0,21,1]]""")]
    [Arguments("""["win_viewport_margins",[2,1001,0,0,0,0]]""")]
    [Arguments("""["win_pos",[2,1001,1,0,4,5]]""")]
    [Arguments("""["grid_resize",[2,4,4]]""")]
    [Arguments("""["win_hide",[2]]""")]
    [Arguments("""["grid_clear",[2]]""")]
    public async Task DiscontinuityStopsAnimationAndTimer(string change)
    {
        var w = Open();
        Redraw(Forward + """,["flush",[]]""");
        await Assert.That(w.ScrollOffset).IsGreaterThan(0);
        Redraw(change + """,["flush",[]]""");
        await Assert.That(w.ScrollOffset).IsZero();
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
    }

    [Test]
    public async Task ABufferSwitchCannotScrollThroughThePreviousBuffer()
    {
        var w = Open();
        grid.ResetViewport(w.Window);
        Redraw(Forward + """,["flush",[]]""");
        await Assert.That(w.ScrollOffset).IsZero();
        await Assert.That(grid[1][0].Text).IsEqualTo("B");
    }

    [Test]
    public async Task FirstScrollAfterLayoutChangeUsesTheNewGeometry()
    {
        var w = Open();
        Redraw("""["win_pos",[2,1001,1,0,4,5]],["flush",[]]""");
        Redraw(Forward + """,["flush",[]]""");
        await Assert.That(w.ScrollOffset is > 0 and < 1).IsTrue();
        await Assert.That(w.Viewport.Row(0)[0].Text).IsEqualTo("A");
    }

    [Test]
    public async Task FractionalTailCannotSkipMultipleNotchesAfterALateRedraw()
    {
        var w = Open();
        grid.Mouse.SampleTrackpad(1, 1, 3, 0);
        var pad = grid.Mouse.Trackpad!;
        grid.Mouse.SampleTrackpad(1, 1, 0, 0.8);
        w.Viewport.Move(20, 3);
        w.CommitViewport(pad.Time + 25, grid.Mouse.Trackpad);
        await Assert.That(w.ScrollOffset is > 2.19 and < 2.21).IsTrue();
    }

    [Test]
    public async Task FractionalInputOnlyAdvancesConfirmedMotionOnItsOwnWindow()
    {
        var w = Open();
        var pad = new Trackpad(w.Id, 1, 0, 100);
        await Assert.That(w.Viewport.Advance(100, pad)).IsEqualTo(Timeout.Infinite);
        w.Viewport.Move(20, 1);
        w.CommitViewport(100, pad);
        w.Viewport.Advance(108, pad with { Grid = 42, Remainder = 0.95 });
        await Assert.That(w.ScrollOffset).IsGreaterThan(0.5);
        w.Viewport.Advance(116, pad with { Remainder = 0.8 });
        await Assert.That(w.ScrollOffset is > 0.19 and < 0.21).IsTrue();
        w.Viewport.Advance(124, pad with { Remainder = 0.1 });
        await Assert.That(w.ScrollOffset).IsLessThan(0.21);
        await Assert.That(w.Viewport.Advance(160, pad)).IsEqualTo(Timeout.Infinite);
        await Assert.That(w.ScrollOffset).IsZero();
    }
}
