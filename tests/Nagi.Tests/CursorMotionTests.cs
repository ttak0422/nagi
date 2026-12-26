using MessagePack;
using Nagi.Configuration;
using Nagi.Neovim;

namespace Nagi.Tests;

public class CursorMotionTests : IDisposable
{
    readonly Grid grid;
    int paints, overlays, paintedRows;

    public CursorMotionTests() => grid = new((g, repaint) =>
    {
        if (!repaint) { overlays++; return; }
        paintedRows = g.Dirty.Count(row => row);
        g.Compose(16);
        paints++;
    });

    public void Dispose() => grid.Graphics.Dispose();

    void Redraw(string events)
    {
        var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson($"[{events}]"));
        try { grid.Redraw(ref reader); }
        finally { reader.Dispose(); }
    }

    void Open() => Redraw("""
        ["grid_resize",[1,40,15],[2,24,10]],
        ["win_pos",[2,1001,1,2,24,10]],
        ["win_viewport",[2,1001,0,10,0,0,50,0]],
        ["grid_cursor_goto",[2,1,1]],["flush",[]]
        """);

    const string Jump = """["grid_cursor_goto",[2,5,11]],["flush",[]]""";

    [Test]
    public async Task WrappedTableMovesAnimateVerticallyWithoutCrossingEmptyCells()
    {
        Open();
        grid.ShiftTableAnchor(1001, 0, 1);
        Redraw("""
            ["win_viewport",[2,1001,0,10,0,6,50,-1]],
            ["grid_cursor_goto",[2,2,1]],["flush",[]]
            """);
        await Assert.That(grid.Motion.Active).IsTrue();
        grid.ShiftTableAnchor(1001, 0, 1);
        Redraw("""
            ["win_viewport",[2,1001,0,10,0,16,50,-1]],
            ["grid_cursor_goto",[2,3,18]],["flush",[]]
            """);
        await Assert.That(grid.Motion.Active).IsFalse();
        await Assert.That(grid.LocalX).IsEqualTo(18);
        Redraw(Jump);
        await Assert.That(grid.Motion.Active).IsTrue();
    }

    void OpenSplits() => Redraw("""
        ["grid_resize",[1,40,15],[2,19,14],[3,20,14]],
        ["win_pos",[2,1001,0,0,19,14],[3,1002,0,20,20,14]],
        ["grid_cursor_goto",[2,4,5]],["flush",[]]
        """);

    const string SwitchRight = """["grid_cursor_goto",[3,4,5]],["flush",[]]""";

    [Test]
    public async Task SplitSwitchUsesScreenCoordinatesAndSurvivesRedraws()
    {
        OpenSplits();
        Redraw(SwitchRight);
        await Assert.That(grid.Motion.Tail).IsEqualTo(new CursorMotion.Position(5, 4, 1));
        await Assert.That((grid.CursorGrid, grid.X, grid.Y)).IsEqualTo((3, 25, 4));
        Redraw("""["grid_line",[2,0,0,[["x"]],false]],["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsTrue();

        Redraw("""["win_hide",[2]],["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsFalse();
        Redraw("""["grid_cursor_goto",[3,4,8]],["flush",[]]""");
        await Assert.That(grid.Motion.Tail).IsEqualTo(new CursorMotion.Position(25, 4, 1));
    }

    [Test]
    [Arguments("""["win_hide",[2]]""")]
    [Arguments("""["grid_resize",[4,4,3]],["win_float_pos",[4,1003,"NW",1,3,16,true,50,1,3,16]]""")]
    [Arguments("""["grid_cursor_goto",[1,14,5]],["flush",[]]""")]
    public async Task SplitSwitchDoesNotAnimateThroughHiddenWindowsFloatsOrTheCommandLine(string change)
    {
        OpenSplits();
        Redraw(change + "," + SwitchRight);
        await Assert.That(grid.Motion.Active).IsFalse();
    }

    const string Prompt = """
        ["grid_resize",[3,16,5],[4,14,3]],
        ["win_float_pos",[3,1002,"NW",1,3,10,false,50,1,3,10],[4,1003,"NW",1,4,11,false,51,2,4,11]],
        ["grid_cursor_goto",[4,0,1]]
        """;

    [Test]
    [Arguments(true)]
    [Arguments(false)]
    public async Task FloatingPromptKeepsMotionAcrossInsertAndClose(bool separateModeRedraw)
    {
        Open();
        // A winbar appears on the old window as the picker opens a separate
        // border behind the prompt, then starts Insert.
        Redraw("""["win_viewport_margins",[2,1001,1,0,0,0]]""");
        Redraw(Prompt);
        if (separateModeRedraw) Redraw("""["flush",[]]""");
        Redraw("""
            ["grid_cursor_goto",[4,0,2]],["mode_change",["insert",1]],["flush",[]]
            """);
        await Assert.That(grid.Motion.Active).IsTrue();
        await Assert.That(grid.Motion.Target).IsEqualTo((4, 13, 4, 1));
        grid.Motion.Stop();
        Redraw("""
            ["win_close",[3],[4]],["grid_destroy",[3],[4]],
            ["grid_cursor_goto",[2,1,1]],["mode_change",["normal",0]],["flush",[]]
            """);
        await Assert.That(grid.Motion.Active).IsTrue();
        await Assert.That(grid.Motion.Tail).IsEqualTo(new CursorMotion.Position(13, 4, 1));
    }

    [Test]
    [Arguments("""["win_hide",[3],[4]],["grid_cursor_goto",[2,7,2]]""")]
    [Arguments("""["win_close",[3],[4]],["grid_destroy",[3],[4]],["flush",[]],["grid_cursor_goto",[2,7,2]]""")]
    [Arguments("""["win_close",[3]],["grid_cursor_goto",[2,4,13]]""")]
    [Arguments("""["grid_resize",[5,4,3]],["win_float_pos",[5,1004,"NW",1,3,9,true,52,3,3,9]]""")]
    public async Task HiddenWindowsAndObscuredCaretsStopFloatMotion(string change)
    {
        Open();
        Redraw(Prompt + """,["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsTrue();
        Redraw(change + """,["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsFalse();
    }

    [Test]
    [Arguments(0, true)]
    [Arguments(6000, false)]
    public async Task RetargetingCanLeaveAnOpenFloatButCannotCrossBackThroughIt(int elapsed, bool active)
    {
        Open();
        grid.SetCursorSettings(new() { Duration = 10, Easing = ScrollEasing.Parse("linear") });
        Redraw("""
            ["grid_resize",[3,10,4]],["win_float_pos",[3,1002,"NW",1,3,12,true,50,1,3,12]],
            ["grid_cursor_goto",[3,1,4]],["flush",[]]
            """);
        grid.Motion.Stop();
        // Start the return to the left of the float, then retarget to its right.
        grid.Motion.Move(2, 3, 2, 1, Environment.TickCount64 - elapsed, grid.CursorSettings, grid.Scroll.Easing);
        Redraw("""["grid_cursor_goto",[2,1,1]],["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsTrue();
        Redraw("""["grid_cursor_goto",[2,5,22]],["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsEqualTo(active);
    }

    [Test]
    public async Task OnlyFinalPositionsStartMotionAndLogicalCursorMovesImmediately()
    {
        Open();
        await Assert.That(grid.Motion.Active).IsFalse();
        Redraw("""["grid_cursor_goto",[2,7,19]]""");
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(paints).IsEqualTo(1);
        Redraw(Jump);
        await Assert.That(paintedRows).IsEqualTo(2);
        await Assert.That((grid.X, grid.Y)).IsEqualTo((13, 6));
        await Assert.That(grid.Motion.Tail).IsEqualTo(new CursorMotion.Position(3, 2, 1));
        await Assert.That(grid.Motion.Active).IsTrue();
        await Assert.That(grid.Dirty).DoesNotContain(true);
    }

    [Test]
    public async Task UnchangedPositionOnlyRepaintsWhenRestoringABlink()
    {
        Open();
        Redraw("""
            ["mode_info_set",[true,[{"blinkwait":10000,"blinkoff":200,"blinkon":100}]]],["flush",[]]
            """);
        const string same = """["grid_cursor_goto",[2,1,1]],["flush",[]]""";
        grid.Cursor.Restart(Environment.TickCount64 - 11000);
        Redraw(same);
        grid.Tick();
        await Assert.That(grid.Cursor.Visible).IsTrue();
        await Assert.That(paints).IsEqualTo(2);
        grid.Cursor.Restart(Environment.TickCount64 - 11000);
        grid.Tick();
        await Assert.That(grid.Cursor.Visible).IsFalse();
        Redraw(same);
        await Assert.That(grid.Cursor.Visible).IsTrue();
        await Assert.That(paints).IsEqualTo(4);
    }

    [Test]
    public async Task DiagonalReversalStartsAtTheVisibleTailAndIncludesWideCells()
    {
        var linear = ScrollEasing.Parse("linear");
        var motion = new CursorMotion();
        motion.Move(2, 0, 1, 1, 0, default, linear);
        motion.Move(2, 16, 9, 2, 100, default, linear);
        motion.Advance(160);
        var halfway = new CursorMotion.Position(8, 5, 1.5);
        await Assert.That(motion.Tail).IsEqualTo(halfway);
        motion.Move(2, 0, 1, 1, 160, default, linear);
        await Assert.That(motion.Tail).IsEqualTo(halfway);
        motion.Advance(220);
        await Assert.That(motion.Tail).IsEqualTo(new CursorMotion.Position(4, 3, 1.25));
        motion.Advance(280);
        await Assert.That(motion.Tail).IsEqualTo(new CursorMotion.Position(0, 1, 1));
        await Assert.That(motion.Active).IsFalse();
    }

    [Test]
    public async Task SmallEditsAreShortAndTheCurveCanFollowScrollOrBeOverridden()
    {
        var motion = new CursorMotion();
        var linear = ScrollEasing.Parse("linear");
        motion.Move(1, 0, 0, 1, 0, default, default);
        motion.Move(1, 1, 0, 1, 100, default, default);
        motion.Advance(130);
        await Assert.That(motion.Tail.X).IsEqualTo(0.75);
        motion.Advance(160);
        await Assert.That(motion.Active).IsFalse();
        motion.Move(1, 11, 0, 1, 200, default, linear);
        motion.Advance(260);
        await Assert.That(motion.Tail.X).IsEqualTo(6);
        motion.Move(1, 18, 0, 1, 260, new() { Easing = ScrollEasing.Bezier(0.5, 1, 0.5, 1) }, linear);
        motion.Advance(320);
        await Assert.That(motion.Tail.X).IsEqualTo(16.5);
        motion.Move(1, 0, 0, 1, 400, new() { Easing = ScrollEasing.Parse("spring") }, linear);
        motion.Advance(520);
        await Assert.That(Math.Abs(motion.Tail.X - 0.18)).IsLessThan(1e-8);
        motion.Advance(700);
        await Assert.That(motion.Active).IsFalse();
    }

    [Test]
    public async Task RapidKeyRepeatDoesNotKeepRestartingTheSlowPartOfEaseIn()
    {
        var easing = ScrollEasing.Parse("quint-in");
        var motion = new CursorMotion();
        for (int x = 0; x <= 48; x++) motion.Move(2, x, 0, 1, x * 16, default, easing);
        await Assert.That(motion.Tail.X is > 40 and < 48).IsTrue();
        motion.Advance(48 * 16 + 60);
        await Assert.That(motion.Active).IsFalse();
    }

    [Test]
    public async Task BlinkStopsTheSmearButTheNextMoveCanStartFromThePreviousCursor()
    {
        Open();
        Redraw("""
            ["hl_attr_define",[8,{"background":123456}]],
            ["mode_info_set",[true,[{"attr_id":8,"blinkwait":100,"blinkoff":200,"blinkon":100}]]],
            ["grid_line",[2,5,11,[["界"],[""]],false]],["flush",[]]
            """);
        Redraw(Jump);
        await Assert.That(grid.Motion.Target.Width).IsEqualTo(2);
        await Assert.That(grid.CursorBackground).IsEqualTo(123456);
        grid.Cursor.Restart(Environment.TickCount64 - 200);
        grid.Tick();
        await Assert.That(grid.Cursor.Visible).IsFalse();
        await Assert.That(grid.Motion.Active).IsFalse();
        Redraw("""["grid_cursor_goto",[2,1,1]],["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsTrue();
        await Assert.That(grid.Motion.Tail).IsEqualTo(new CursorMotion.Position(13, 6, 2));
    }

    [Test]
    public async Task CursorTickClearsTheOverlayWithoutRepaintingTextOrSchedulingAnotherFrame()
    {
        Open();
        grid.SetCursorSettings(new() { Duration = 0.001 });
        Redraw(Jump);
        await Task.Delay(10);
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(grid.Motion.Active).IsFalse();
        grid.Tick();
        await Assert.That(paints).IsEqualTo(2);
        await Assert.That(overlays).IsEqualTo(1);
    }

    [Test]
    public async Task LiveOptionsStopMotionAndRespectPendingRedraws()
    {
        Open();
        Redraw(Jump);
        grid.SetScroll(new(ScrollEasing.Parse("linear"), null, null));
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(overlays).IsEqualTo(1);
        grid.SetCursorSettings(new() { Easing = ScrollEasing.Parse("spring") });
        Redraw("""["grid_cursor_goto",[2,5,1]],["flush",[]]""");
        grid.SetScroll(default);
        await Assert.That(grid.Motion.Active).IsTrue();
        Redraw("""["grid_cursor_goto",[2,2,7]]""");
        grid.SetCursorSettings(new() { Smear = false });
        await Assert.That(grid.Motion.Active).IsFalse();
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(paints).IsEqualTo(3);
        await Assert.That(overlays).IsEqualTo(1);
        Redraw("""["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsFalse();
        grid.SetCursorSettings(new() { Duration = 0 });
        Redraw(Jump);
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
    }

    [Test]
    public async Task BufferSwitchDiscardsThePreviousCursor()
    {
        Open();
        Redraw(Jump);
        grid.ResetViewport(1001);
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        Redraw("""["grid_cursor_goto",[2,1,1]],["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsFalse();
    }

    [Test]
    [Arguments("""["grid_cursor_goto",[1,12,1]]""")]
    [Arguments("""["grid_resize",[5,40,1]],["msg_set_pos",[5,14,false," ",0,3]],["grid_cursor_goto",[5,0,4]]""")]
    [Arguments("""["grid_resize",[1,41,15]]""")]
    [Arguments("""["win_pos",[2,1001,2,2,24,10]]""")]
    [Arguments("""["win_viewport_margins",[2,1001,1,0,0,0]]""")]
    [Arguments("""["grid_scroll",[2,0,10,0,24,1,0]]""")]
    [Arguments("""["win_viewport",[2,1001,4,14,6,11,50,4]],["grid_cursor_goto",[2,1,11]]""")]
    [Arguments("""["grid_resize",[3,4,4]],["win_float_pos",[3,1002,"NW",1,3,5,true,50,1,3,5]]""")]
    [Arguments("""["win_hide",[2]]""")]
    [Arguments("""["busy_start",[]]""")]
    [Arguments("""["mode_change",["insert",1]]""")]
    public async Task DiscontinuitiesClearTheMotion(string change)
    {
        Open();
        Redraw(Jump);
        await Assert.That(grid.Motion.Active).IsTrue();
        Redraw(change + """,["flush",[]]""");
        await Assert.That(grid.Motion.Active).IsFalse();
    }
}
