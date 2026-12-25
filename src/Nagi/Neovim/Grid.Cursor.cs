using Nagi.Configuration;

namespace Nagi.Neovim;

sealed partial class Grid
{
    public CursorSettings CursorSettings { get; private set; }
    public readonly CursorMotion Motion = new();
    public int CursorBackground { get; private set; }
    bool cursorPlaced, clearSmear;

    public void SetCursorSettings(CursorSettings settings)
    {
        if (settings == CursorSettings) return;
        CursorSettings = settings;
        StopSmear();
    }

    void StopSmear(bool reset = false)
    {
        clearSmear |= Motion.Active;
        Motion.Stop(reset);
    }

    void ResetSmear(WindowGrid layer)
    {
        if (layer.Id == Motion.Target.Grid) StopSmear(reset: true);
    }

    // Resolve once per committed redraw. Intermediate grid_cursor_goto events
    // can refer to windows that have moved or disappeared by the final flush.
    void CommitCursor(long now)
    {
        if (!Cursor.Visible)
        {
            // A blink hides the shape but retains the last known position.
            StopSmear(reset: Cursor.Busy);
            return;
        }
        if (!cursorPlaced || !windows.TryGetValue(CursorGrid, out var layer) ||
            !layer.Visible || layer.Separate || FontSize(layer.Window) != null || layer.ScrollOffset != 0 ||
            (uint)LocalX >= layer.Width || (uint)LocalY >= layer.Height)
        {
            StopSmear(reset: true);
            return;
        }
        var row = layer[LocalY];
        var cell = row[LocalX];
        int x = layer.Left + LocalX, y = layer.Top + LocalY;
        int width = LocalX + 1 < row.Length && row[LocalX + 1].Text == "" ? 2 : 1;
        int decoration = Colors(cell.Style, false).flags >> 8;
        if (cell.Text == "" || decoration is not (0 or 81) ||
            LocalX + width > layer.Columns || LocalY >= layer.Rows ||
            x < 0 || x + width > Width || (uint)y >= Height)
        {
            StopSmear(reset: true);
            return;
        }
        Motion.Move(layer.Id, x, y, width, now, CursorSettings, Scroll.Easing);
        CursorBackground = Colors(cell.Style, true).bg;
        // The smear is composited above the bitmap. Fall back to the regular
        // in-window cursor whenever the swept area could touch another layer.
        var tail = Motion.Tail;
        foreach (var other in layers)
        {
            if (other == layer) continue;
            int outset = other.Floating ? 1 : 0;
            if (other.Left - outset < Math.Max(x + width, tail.X + tail.Width) &&
                other.Left + other.Columns + outset > Math.Min(x, tail.X) &&
                other.Top - outset < Math.Max(y, tail.Y) + 1 &&
                other.Top + other.Rows + outset > Math.Min(y, tail.Y))
            {
                StopSmear(reset: true);
                return;
            }
        }
    }
}
