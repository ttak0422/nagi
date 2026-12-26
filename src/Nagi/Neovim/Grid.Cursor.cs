using Nagi.Configuration;

namespace Nagi.Neovim;

sealed partial class Grid
{
    public CursorSettings CursorSettings { get; private set; }
    public readonly CursorMotion Motion = new();
    public int CursorBackground { get; private set; }
    bool cursorPlaced, clearSmear, resetLocalSmear;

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
        else if (Motion.Active && layer.Id == Motion.OriginGrid) StopSmear();
    }

    // An unscaled float uses the same screen cells as a split, even though
    // its text is painted separately. Message grids have no window handle.
    bool UsesScreenCells(WindowGrid layer) =>
        (!layer.Floating || layer.Window > 0) && layer.Scale == 1 &&
        layer.ScrollOffset == 0 && FontSize(layer.Window) == null;

    // Resolve once per committed redraw. Intermediate grid_cursor_goto events
    // can refer to windows that have moved or disappeared by the final flush.
    void CommitCursor(long now)
    {
        if (resetLocalSmear)
        {
            resetLocalSmear = false;
            // Opening a picker can change the old window's winbar and then
            // enter Insert in the next redraw. Keep the focus transition.
            if (Motion.Target.Grid == CursorGrid && (!Motion.Active || Motion.OriginGrid == CursorGrid))
                StopSmear(reset: true);
        }
        if (!cursorPlaced || !windows.TryGetValue(CursorGrid, out var layer) ||
            !layer.Visible || !UsesScreenCells(layer) ||
            (uint)LocalX >= layer.Width || (uint)LocalY >= layer.Height)
        {
            StopSmear(reset: true);
            return;
        }
        if (!Cursor.Visible)
        {
            // A blink hides the shape but retains the last known position.
            StopSmear(reset: Cursor.Busy);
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
        if (!Motion.Active) return;
        foreach (var other in layers)
        {
            // A floating prompt may have its own border or backdrop underneath.
            if (other == layer || (layer.Floating && other.Order < layer.Order) ||
                (layer.Id != 1 && !other.Floating && UsesScreenCells(other))) continue;

            // The trail can leave its own float, but the destination caret
            // must still be visible if that float stays open.
            bool leaving = other.Floating && other.Id == Motion.OriginGrid;
            var tail = leaving ? new CursorMotion.Position(x, y, width) : Motion.Tail;
            int outset = other.Floating && !leaving ? 1 : 0;
            if (other.Left - outset < Math.Max(x + width, tail.X + tail.Width) &&
                other.Left + other.Columns + outset > Math.Min(x, tail.X) &&
                other.Top - outset < Math.Max(y, tail.Y) + 1 &&
                other.Top + other.Rows + outset > Math.Min(y, tail.Y))
            {
                StopSmear();
                return;
            }
        }
    }
}
