using MessagePack;
using Nagi.Configuration;
using Nagi.Neovim;

namespace Nagi.Tests;

public class ViewportTests : IDisposable
{
    readonly Grid grid = new((g, _) => { g.Compose(16); g.Mouse.Publish(g.VisibleLayers); });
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
    public async Task TableAnchorChangesPreserveRealScrollingAtTheWindowEdge()
    {
        var w = Open();
        // At the bottom of a tall cell the topfill stays constant while the
        // source row moves down one slice. Leaving it restores all 14 slices.
        w.Viewport.ShiftAnchor(0, 1);
        Redraw("""
            ["grid_line",[2,1,0,[["B"]],false]],
            ["win_viewport",[2,1001,0,1,0,81,20,0]],["flush",[]]
            """);
        await Assert.That(w.ScrollOffset is > 0 and < 1).IsTrue();
        w.Viewport.Advance(Environment.TickCount64 + 500, null);
        w.Viewport.ShiftAnchor(0, -14);
        w.Viewport.ShiftAnchor(1, 2);
        Redraw("""["win_viewport",[2,1001,1,2,1,0,20,15]],["flush",[]]""");
        await Assert.That(w.ScrollOffset is > 0 and < 1).IsTrue();
        w.Viewport.Advance(Environment.TickCount64 + 500, null);
        Redraw("""["win_viewport",[2,1001,1,2,1,1,20,0]],["flush",[]]""");
        await Assert.That(w.ScrollOffset).IsZero();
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
    public async Task RepeatedEaseInRetainsElapsedTimeAndReversesFromTheVisibleRow()
    {
        var w = Open();
        var scroll = new ScrollSettings(ScrollEasing.Parse("quad-in"), 0.1, null);
        w.Viewport.Move(20, 1);
        w.CommitViewport(100, null, scroll);
        w.Viewport.Move(20, 1);
        w.CommitViewport(150, null, scroll);
        // A half-frame head start puts the two moves at 54 and 4 ms.
        await Assert.That(Math.Abs(w.ScrollOffset - (2 - 0.54 * 0.54 - 0.04 * 0.04))).IsLessThan(1e-8);
        w.Viewport.Advance(196, null);
        await Assert.That(w.ScrollOffset).IsEqualTo(0.75);
        w.Viewport.Move(20, -1);
        w.CommitViewport(196, null, scroll);
        await Assert.That(w.ScrollOffset is < 0 and > -0.25).IsTrue();
        await Assert.That(w.Viewport.Advance(296, null)).IsEqualTo(Timeout.Infinite);
    }

    [Test]
    public async Task SpringUsesTheConfiguredTailAndSettles()
    {
        var w = Open();
        var scroll = new ScrollSettings(ScrollEasing.Parse("spring"), 0.2, 2);
        w.Viewport.Move(20, 3);
        w.CommitViewport(100, null, scroll);
        await Assert.That(w.ScrollOffset is > 1.9 and < 2).IsTrue();
        w.Viewport.Advance(296, null);
        await Assert.That(Math.Abs(w.ScrollOffset - 0.02)).IsLessThan(1e-8);
        await Assert.That(w.Viewport.Advance(500, null)).IsEqualTo(Timeout.Infinite);
    }

    bool? Request(string name, string value)
    {
        var events = new UiEvents(grid, false);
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
    public async Task LiveOptionsCancelMotionAndKeepPendingRedraws()
    {
        var w = Open();
        await Assert.That(Request("scroll_easing", "\"linear\"")).IsTrue();
        await Assert.That(Request("scroll_duration", "0.15")).IsTrue();
        await Assert.That(Request("scroll_max_lines", "1")).IsTrue();
        Redraw(Forward + """,["flush",[]]""");
        await Assert.That(w.ScrollOffset).IsGreaterThan(0);
        await Assert.That(Request("scroll_duration", "0.15")).IsTrue();
        await Assert.That(w.ScrollOffset).IsGreaterThan(0);
        await Assert.That(Request("scroll_duration", "0")).IsTrue();
        await Assert.That(w.ScrollOffset).IsZero();
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        Redraw(Forward + """,["flush",[]]""");
        await Assert.That(w.ScrollOffset).IsZero();
        Redraw(Forward);
        await Assert.That(Request("scroll_easing", "[0.22,1,0.36,1]")).IsTrue();
        await Assert.That(Request("scroll_duration", "\"auto\"")).IsTrue();
        await Assert.That(Request("scroll_max_lines", "\"auto\"")).IsTrue();
        await Assert.That(w.ScrollOffset).IsZero();
        Redraw("""["flush",[]]""");
        await Assert.That(w.ScrollOffset).IsGreaterThan(0);
        await Assert.That(grid.Scroll.Easing).IsEqualTo(ScrollEasing.Bezier(0.22, 1, 0.36, 1));
        await Assert.That(grid.Scroll.Duration).IsNull();
        await Assert.That(grid.Scroll.MaxLines).IsNull();
    }

    [Test]
    [Arguments("scroll_easing", "\"unknown\"")]
    [Arguments("scroll_easing", "[0,1,2,1]")]
    [Arguments("scroll_easing", "[0,1,1]")]
    [Arguments("scroll_duration", "-1")]
    [Arguments("scroll_duration", "\"0.1\"")]
    [Arguments("scroll_max_lines", "0.25")]
    [Arguments("scroll_max_lines", "3000000000")]
    [Arguments("pdf_scrollbars", "1")]
    [Arguments("pdf_cursor", "1")]
    [Arguments("markdown_heading_scale", "[1,1,0,1,1,1]")]
    [Arguments("window_padding", "[2,3,4,-1]")]
    [Arguments("missing", "true")]
    public async Task RejectInvalidLiveValuesWithoutStoppingAnimation(string name, string value)
    {
        var w = Open();
        Redraw(Forward + """,["flush",[]]""");
        await Assert.That(Request(name, value)).IsFalse();
        await Assert.That(grid.Scroll).IsEqualTo(default(ScrollSettings));
        await Assert.That(w.ScrollOffset).IsGreaterThan(0);
    }

    [Test]
    public async Task FractionalAdvanceIsNotReplayedOnTheNextNotch()
    {
        var w = Open();
        var scroll = new ScrollSettings(ScrollEasing.Parse("linear"), 0.15, null);
        w.Viewport.Move(20, 1);
        w.CommitViewport(100, new Trackpad(w.Id, 1, 0.8, 100), scroll);
        await Assert.That(w.ScrollOffset is > 0.19 and < 0.21).IsTrue();
        w.Viewport.Move(20, 1);
        w.CommitViewport(108, new Trackpad(w.Id, 1, 0, 108), scroll);
        w.Viewport.Advance(132, null);
        await Assert.That(w.ScrollOffset is > 0.9 and < 1.05).IsTrue();
    }

    [Test]
    public async Task FractionalTailRespectsTheAnimatedLineLimit()
    {
        var w = Open();
        w.Viewport.Move(20, 3);
        w.CommitViewport(100, new Trackpad(w.Id, 1, 0.5, 100), new(default, null, 1));
        await Assert.That(w.ScrollOffset).IsEqualTo(0.5);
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
