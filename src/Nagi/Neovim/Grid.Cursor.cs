using Nagi.Configuration;

namespace Nagi.Neovim;

sealed partial class Grid
{
    public readonly Cursor Cursor = new();
    public int CursorGrid => position.Grid;
    public int LocalX => position.Column;
    public int LocalY => position.Row;
    public CursorSettings CursorSettings { get; private set; }
    public readonly CursorMotion Motion = new();
    public int CursorBackground { get; private set; }
    (int Grid, int Row, int Column) position;
    (int Grid, int Row, int Column)? pendingCursor;
    int tableGrid;
    bool clearSmear, resetLocalSmear;

    public void ShiftTableAnchor(int window, int row, int shift)
    {
        foreach (var layer in layers)
        {
            if (layer.Window != window) continue;
            layer.Viewport.ShiftAnchor(row, shift);
            if (layer.Id == CursorGrid) tableGrid = layer.Id;
        }
    }

    void RestartCursor()
    {
        Cursor.Restart(Environment.TickCount64);
        DamageCursor();
    }

    // A redraw may visit several rows before flush. Only the old and final
    // positions reach the bitmap, but even a repeated goto resets blinking.
    void CommitCursor(long now)
    {
        if (pendingCursor is not { } next) return;
        pendingCursor = null;
        bool visible = Cursor.Visible;
        Cursor.Restart(now);
        if (position == next && visible == Cursor.Visible) return;
        // A continuation may only have text in another column. Keep vertical
        // motion smooth without stretching the cursor across empty cells.
        if (tableGrid == CursorGrid && next.Grid == CursorGrid && next.Column != LocalX)
            StopSmear(reset: true);
        DamageCursor();
        position = next;
        DamageCursor();
    }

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

    void UpdateSmear(long now)
    {
        if (resetLocalSmear)
        {
            resetLocalSmear = false;
            // Opening a picker can change the old window's winbar and then
            // enter Insert in the next redraw. Keep the focus transition.
            if (Motion.Target.Grid == CursorGrid && (!Motion.Active || Motion.OriginGrid == CursorGrid))
                StopSmear(reset: true);
        }
        if (!windows.TryGetValue(CursorGrid, out var layer) ||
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
        var (_, background, flags) = Colors(cell.Style, true);
        if (cell.Text == "" || (flags >> 8) is not (0 or 81) ||
            LocalX + width > layer.Columns || LocalY >= layer.Rows ||
            x < 0 || x + width > Width || (uint)y >= Height)
        {
            StopSmear(reset: true);
            return;
        }
        Motion.Move(layer.Id, x, y, width, now, CursorSettings, Scroll.Easing);
        CursorBackground = background;
        if (Motion.Active && Obscured(layer, x, y, width)) StopSmear();
    }

    bool Obscured(WindowGrid layer, int x, int y, int width)
    {
        var tail = Motion.Tail;
        double left = Math.Min(x, tail.X), right = Math.Max(x + width, tail.X + tail.Width);
        double top = Math.Min(y, tail.Y), bottom = Math.Max(y, tail.Y) + 1;
        foreach (var other in layers)
        {
            // A floating prompt may have its own border or backdrop underneath.
            if (other == layer || (layer.Floating && other.Order < layer.Order) ||
                (layer.Id != 1 && !other.Floating && UsesScreenCells(other))) continue;

            // The trail can leave its own float, but the destination caret
            // must still be visible if that float stays open.
            if (other.Floating && other.Id == Motion.OriginGrid &&
                Overlaps(other, tail.X, tail.Y, tail.X + tail.Width, tail.Y + 1, 1) &&
                !Overlaps(other, x, y, x + width, y + 1, 0)) continue;
            if (Overlaps(other, left, top, right, bottom, other.Floating ? 1 : 0)) return true;
        }
        return false;
    }

    static bool Overlaps(WindowGrid window, double left, double top, double right, double bottom, int outset) =>
        window.Left - outset < right && window.Left + window.Columns + outset > left &&
        window.Top - outset < bottom && window.Top + window.Rows + outset > top;
}
