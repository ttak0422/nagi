using MessagePack;
using Nagi.Neovim;

namespace Nagi.Tests;

public class GridTests : IDisposable
{
    int frames;
    readonly Grid grid;

    public GridTests() => grid = new Grid((g, _) => { g.Compose(16); frames++; });
    public void Dispose() => grid.Graphics.Dispose();

    [Test]
    [Arguments("[0,\"\"]")]
    [Arguments("[-1,\"\"]")]
    [Arguments("[2147483648,\"\"]")]
    [Arguments("[1,42]")]
    [Arguments("[1,\"https://example.org\"]")]
    public async Task MirrorRequiresValidTokenAndNoPresetSource(string args)
    {
        var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson(
            $$"""["nagi_mirror_open",{{args}}]"""));
        bool? accepted;
        try
        {
            reader.ReadArrayHeader();
            accepted = new UiEvents(grid, false).Request(ref reader);
        }
        finally { reader.Dispose(); }
        await Assert.That(accepted).IsFalse();
    }

    void InitializeGrid()
    {
        Redraw("grid_resize", 1, 4, 3);
        Redraw("flush");
        grid.Tick();
    }

    [Test]
    public async Task CrtSleepsUntilTheFirstGridAndAfterDisable()
    {
        grid.SetCrt(grid.Crt with { Enabled = true, Noise = 0.2, BurnIn = 0 });
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        InitializeGrid();
        await Assert.That(grid.Tick()).IsGreaterThan(0);
        int before = frames;
        grid.SetCrt(grid.Crt with { Enabled = false });
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(frames).IsEqualTo(before + 1);
        grid.SetCrt(grid.Crt with { Bloom = 0 });
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(frames).IsEqualTo(before + 1);
    }

    [Test]
    public async Task CrtFadesChangesOnlyWhenThereIsAnEarlierFrame()
    {
        grid.SetCrt(grid.Crt with { Enabled = true });
        InitializeGrid();
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(grid.CrtFadeMs).IsZero();

        grid.Dirty[0] = true;
        int delay = grid.Tick();
        await Assert.That(delay).IsGreaterThan(0);
        await Assert.That(grid.CrtFadeMs).IsEqualTo(240);

        Redraw("grid_resize", 1, 5, 4);
        Redraw("flush");
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(grid.CrtFadeMs).IsZero();
    }

    [Test]
    public async Task StaticCrtSettingsPresentOnceWithoutRedrawingText()
    {
        InitializeGrid();
        int before = frames;
        grid.SetCrt(grid.Crt with { Enabled = true, BurnIn = 0 });
        await Assert.That(grid.Dirty).DoesNotContain(true);
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        grid.SetCrt(grid.Crt);
        grid.Tick();
        await Assert.That(frames).IsEqualTo(before + 1);
    }

    [Test]
    public async Task PreviewFramesWakeOnlyWhenDue()
    {
        InitializeGrid();
        int before = frames;
        grid.SchedulePreview(1, Environment.TickCount64 - 100, 10);
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(frames).IsEqualTo(before + 1);
        grid.Tick();
        await Assert.That(frames).IsEqualTo(before + 1);
    }

    [Test]
    public async Task DrawOnceAfterFlush()
    {
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(frames).IsZero();
        Redraw("grid_resize", 1, 4, 3);
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        await Assert.That(frames).IsZero();
        Redraw("flush");
        grid.Tick();
        await Assert.That(frames).IsEqualTo(1);
        await Assert.That(grid.Dirty).DoesNotContain(true);
    }

    [Test]
    public async Task RedrawOnlyOnFontSizeChange()
    {
        InitializeGrid();
        Redraw("grid_resize", 2, 4, 3);
        Redraw("win_pos", 2, 1000, 0, 0, 4, 3);
        Redraw("flush");
        grid.SetFontSize(1000, 16.5);
        await Assert.That(frames).IsEqualTo(3);
        await Assert.That(grid.FontSize(1000)).IsEqualTo(16.5);
        grid.SetFontSize(1000, 16.5);
        grid.SetFontSize(1000, null);
        grid.SetFontSize(1000, 0);
        grid.SetFontSize(1000, double.NaN);
        grid.Tick();
        await Assert.That(frames).IsEqualTo(4);
        await Assert.That(grid.FontSize(1000)).IsNull();
    }

    [Test]
    public async Task WindowSizeFollowsLayoutAndReturnsControlOnReset()
    {
        List<(int, int, int)> requests = [];
        grid.ResizeGrid = (id, width, height) => requests.Add((id, width, height));
        Redraw("grid_resize", 1, 80, 24);
        Redraw("grid_resize", 2, 40, 20);
        Redraw("win_pos", 2, 1000, 0, 0, 40, 20);
        Redraw("grid_resize", 4, 39, 20);
        Redraw("win_pos", 4, 1001, 0, 41, 39, 20);
        Redraw("flush");
        grid.SetFontSize(1001, 20);
        Redraw("grid_resize", 4, 31, 16);
        Redraw("grid_cursor_goto", 4, 4, 8);
        Redraw("flush");
        await Assert.That(grid.X).IsEqualTo(51);
        await Assert.That(grid.Y).IsEqualTo(5);
        Redraw("win_pos", 4, 1001, 0, 51, 29, 20);
        Redraw("flush");
        grid.SetFontSize(1001, null);
        await Assert.That(requests.Count).IsEqualTo(3);
        await Assert.That(requests[0]).IsEqualTo((4, 31, 16));
        await Assert.That(requests[1]).IsEqualTo((4, 23, 16));
        await Assert.That(requests[2]).IsEqualTo((4, 0, 0));
    }

    [Test]
    public async Task HiddenWindowRetainsSizeWithoutRepainting()
    {
        InitializeGrid();
        grid.SetFontSize(1000, 18);
        Redraw("grid_resize", 2, 4, 3);
        Redraw("win_pos", 2, 1000, 0, 0, 4, 3);
        Redraw("flush");
        Redraw("win_hide", 2);
        Redraw("flush");
        int before = frames;
        grid.SetFontSize(1000, 20);
        await Assert.That(frames).IsEqualTo(before);
        Redraw("win_pos", 2, 1000, 0, 0, 4, 3);
        Redraw("flush");
        await Assert.That(grid.Layers.Single().Scale).IsEqualTo(1.25);
        Redraw("grid_destroy", 2);
        Redraw("grid_resize", 2, 4, 3);
        Redraw("win_pos", 2, 1001, 0, 0, 4, 3);
        Redraw("flush");
        await Assert.That(grid.Layers.Single().Scale).IsEqualTo(1);
    }

    [Test]
    public async Task BlinkDeadlinesAndMovement()
    {
        InitializeGrid();
        CursorModes(true);
        Redraw("flush");
        var cursor = grid.Cursor;
        cursor.Restart(0);
        foreach (var (time, delay, visible) in new[] { (699, 1, true), (700, 400, false),
                     (1100, 250, true), (1350, 400, false) })
        {
            await Assert.That(cursor.Tick(time)).IsEqualTo(delay);
            await Assert.That(cursor.Visible).IsEqualTo(visible);
        }
        Redraw("grid_cursor_goto", 1, 0, 1);
        Redraw("flush");
        await Assert.That(cursor.Visible).IsTrue();
    }

    [Test]
    public async Task BusyAndDisabledCursorDoNotScheduleFrames()
    {
        InitializeGrid();
        CursorModes(true);
        Redraw("flush");
        Redraw("busy_start");
        Redraw("flush");
        await Assert.That(grid.Cursor.Visible).IsFalse();
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
        Redraw("busy_stop");
        Redraw("flush");
        await Assert.That(grid.Cursor.Visible).IsTrue();
        await Assert.That(grid.Cursor.Style.Shape).IsEqualTo(CursorShape.Vertical);
        CursorModes(false);
        Redraw("flush");
        await Assert.That(grid.Cursor.Style.Shape).IsEqualTo(CursorShape.Block);
        await Assert.That(grid.Tick()).IsEqualTo(Timeout.Infinite);
    }

    [Test]
    public async Task GridLinesReuseAsciiAndPreserveGraphemesAndStyleRuns()
    {
        Redraw("grid_resize", 1, 9, 1);
        var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson("""
            [["grid_line", [1,0,0,[["a",1],["日"],[""],["é",2],["a"],["👩‍💻"],[""],[" ",3,2]],false]],["flush",[]]]
            """));
        try { grid.Redraw(ref reader); }
        finally { reader.Dispose(); }
        Cell[] expected = [
            new("a", 1), new("日", 1), new("", 1), new("é", 2), new("a", 2),
            new("👩‍💻", 2), new("", 2), new(" ", 3), new(" ", 3)
        ];
        for (int i = 0; i < expected.Length; i++) await Assert.That(grid[0][i]).IsEqualTo(expected[i]);
        await Assert.That(ReferenceEquals(grid[0][0].Text, grid[0][4].Text)).IsTrue();
    }

    [Test]
    public async Task ScrollRespectsBoundsAndClearsExposedCells()
    {
        var buffer = new WindowGrid(2);
        buffer.Resize(4, 3);
        buffer[0].Fill(new("a", 1));
        buffer[1].Fill(new("b", 2));
        buffer[2].Fill(new("c", 3));
        buffer.Scroll(0, 3, 1, 3, -1);
        await Assert.That(buffer[0][1]).IsEqualTo(default(Cell));
        await Assert.That(buffer[1][1].Text).IsEqualTo("a");
        await Assert.That(buffer[2][1].Text).IsEqualTo("b");
        await Assert.That(buffer[2][0].Text).IsEqualTo("c");
        await Assert.That(buffer[2][3].Text).IsEqualTo("c");
        buffer.Scroll(0, 3, 1, 3, 1);
        await Assert.That(buffer[0][1].Text).IsEqualTo("a");
        await Assert.That(buffer[1][1].Text).IsEqualTo("b");
        await Assert.That(buffer[2][1]).IsEqualTo(default(Cell));
    }

    [Test]
    public async Task FragmentedTerminalQueries()
    {
        grid.Background = 0x19a7d3;
        List<string> replies = [];
        grid.Graphics.Reply = replies.Add;
        grid.Graphics.Receive("\e]11;", grid);
        grid.Graphics.Receive("?\e", grid);
        grid.Graphics.Receive("\\\e[5n", grid);
        await Assert.That(replies.Count).IsEqualTo(2);
        await Assert.That(replies[0]).IsEqualTo("\e]11;rgb:19/a7/d3");
        await Assert.That(replies[1]).IsEqualTo("\e[0n");
    }

    void Redraw(string name, params ReadOnlySpan<int> args)
    {
        using var writer = new MessagePackWriter();
        writer.WriteArrayHeader(1);
        writer.WriteArrayHeader(2);
        writer.WriteString(name);
        writer.WriteArrayHeader(args.Length);
        foreach (int value in args) writer.WriteInt32(value);
        using var bytes = new MemoryStream();
        writer.WriteTo(bytes);
        var reader = new MessagePackReader(bytes.ToArray());
        try { grid.Redraw(ref reader); }
        finally { reader.Dispose(); }
    }

    void CursorModes(bool enabled)
    {
        using var writer = new MessagePackWriter();
        writer.WriteArrayHeader(1);
        writer.WriteArrayHeader(2);
        writer.WriteString("mode_info_set");
        writer.WriteArrayHeader(2);
        writer.WriteBoolean(enabled);
        writer.WriteArrayHeader(1);
        writer.WriteMapHeader(4);
        writer.WriteString("cursor_shape"); writer.WriteString("vertical");
        writer.WriteString("blinkwait"); writer.WriteInt32(700);
        writer.WriteString("blinkoff"); writer.WriteInt32(400);
        writer.WriteString("blinkon"); writer.WriteInt32(250);
        using var bytes = new MemoryStream();
        writer.WriteTo(bytes);
        var reader = new MessagePackReader(bytes.ToArray());
        try { grid.Redraw(ref reader); }
        finally { reader.Dispose(); }
    }
}
