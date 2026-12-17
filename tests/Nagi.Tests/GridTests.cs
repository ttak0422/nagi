using MessagePack;
using Nagi.Neovim;

namespace Nagi.Tests;

public class GridTests : IDisposable
{
    int frames;
    readonly Grid grid;

    public GridTests() => grid = new Grid(_ => frames++);
    public void Dispose() => grid.Graphics.Dispose();

    void InitializeGrid()
    {
        Redraw("grid_resize", 1, 4, 3);
        Redraw("flush");
        grid.Tick();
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
        grid.SetFontSize(16.5);
        await Assert.That(frames).IsEqualTo(2);
        await Assert.That(grid.FontSizeOverride).IsEqualTo(16.5);
        grid.SetFontSize(16.5);
        grid.SetFontSize(null);
        grid.SetFontSize(0);
        grid.SetFontSize(double.NaN);
        grid.Tick();
        await Assert.That(frames).IsEqualTo(3);
        await Assert.That(grid.FontSizeOverride).IsNull();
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
    public async Task ScrollRespectsBoundsAndClearsExposedCells()
    {
        InitializeGrid();
        grid[0].Fill(new("a", 1));
        grid[1].Fill(new("b", 2));
        grid[2].Fill(new("c", 3));
        grid.Scroll(0, 3, 1, 3, -1);
        await Assert.That(grid[0][1]).IsEqualTo(default(Cell));
        await Assert.That(grid[1][1].Text).IsEqualTo("a");
        await Assert.That(grid[2][1].Text).IsEqualTo("b");
        await Assert.That(grid[2][0].Text).IsEqualTo("c");
        await Assert.That(grid[2][3].Text).IsEqualTo("c");
        grid.Scroll(0, 3, 1, 3, 1);
        await Assert.That(grid[0][1].Text).IsEqualTo("a");
        await Assert.That(grid[1][1].Text).IsEqualTo("b");
        await Assert.That(grid[2][1]).IsEqualTo(default(Cell));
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
