namespace Nagi.Neovim;

readonly record struct Insets(int Top, int Bottom, int Left, int Right);

// Neovim sends grid_line/grid_scroll for the destination *before* win_viewport.
// Keep the last committed rows separate from the mutable grid. A two-screen
// ring keeps the outgoing rows available across repeated scrolls and reversals.
sealed class Viewport(int id)
{
    const int FrameInterval = 8;
    Cell[] rows = [];
    int width, origin;
    int? lineCount;
    long delta, start, next, notchTime;
    double distance, notchRows;
    int duration;
    int firstChanged = int.MaxValue, endChanged;
    public double Offset { get; private set; }
    public Insets Margins { get; private set; }

    public void Damage(int first, int end)
    {
        firstChanged = Math.Min(firstChanged, first);
        endChanged = Math.Max(endChanged, end);
    }

    public void Reset(bool newBuffer = false)
    {
        if (newBuffer) lineCount = null;
        delta = 0;
        Offset = 0;
        rows = [];
    }

    public void SetMargins(Insets value)
    {
        Margins = value;
        Reset();
    }

    public void Move(int count, int change)
    {
        // Editing lines above a window also changes its topline.
        if (lineCount != count)
        {
            delta = 0;
            Offset = 0;
            Damage(0, int.MaxValue);
        }
        else delta += change;
        lineCount = count;
    }

    int Index(int y) => (origin + (y - Margins.Top) * width + rows.Length) % rows.Length;
    public ReadOnlySpan<Cell> Row(int y) => rows.AsSpan(Index(y), width);

    public void Commit(int columns, int height, ReadOnlySpan<Cell> cells, long now, Trackpad? input)
    {
        if (!lineCount.HasValue || (firstChanged >= endChanged && delta == 0 && rows.Length != 0)) return;
        int first = Margins.Top, end = height - Margins.Bottom;
        int visible = end - first;
        if (visible <= 0 || Margins.Left + Margins.Right >= columns) return;
        if (rows.Length == 0)
        {
            width = columns;
            rows = new Cell[checked(visible * width * 2)];
            origin = 0;
            Damage(first, end);
        }
        else if (delta != 0)
        {
            // Large jumps have approximate deltas and no continuous overlap.
            Offset = Math.Abs(delta) >= visible ? 0 : Math.Clamp(Offset + delta, 1 - visible, visible - 1);
            if (Offset != 0)
            {
                origin = Index(first + (int)delta);
                notchRows = 0;
                if (input is { } p && p.Grid == id && now - p.Time < 75 &&
                    Math.Sign(p.Steps) == Math.Sign(delta) && Math.Sign(delta) == Math.Sign(Offset))
                {
                    notchTime = p.Time;
                    notchRows = Math.Abs((double)delta / p.Steps);
                }
                duration = notchRows > 0 ? 58 : Math.Min(155, 80 + (int)Math.Abs(Offset) * 5);
                distance = Offset;
                // Start a half-frame into the transition for immediate feedback.
                start = now - FrameInterval / 2;
                next = now;
                Advance(now, input);
            }
            Damage(first, end);
        }
        int from = Math.Max(first, firstChanged), to = Math.Min(end, endChanged);
        if (from < to)
        {
            var source = cells.Slice(from * width, (to - from) * width);
            int dest = Index(from), count = Math.Min(source.Length, rows.Length - dest);
            source[..count].CopyTo(rows.AsSpan(dest));
            source[count..].CopyTo(rows);
        }
        firstChanged = int.MaxValue;
        endChanged = 0;
        delta = 0;
    }

    public int Advance(long now, Trackpad? input)
    {
        if (Offset == 0) return Timeout.Infinite;
        if (now >= next)
        {
            double t = Math.Clamp((now - start) / (double)duration, 0, 1);
            double value = Math.Min(Math.Abs(Offset), Math.Abs(distance) * (1 - t) * (1 - t));
            // The fractional tail applies to just the last confirmed notch,
            // never to a whole swipe or to a predicted row past EOF.
            if (notchRows > 0 && input is { } p && p.Grid == id && p.Time == notchTime &&
                Math.Sign(p.Remainder) == Math.Sign(distance))
                value = Math.Min(value, Math.Abs(distance) - notchRows * Math.Abs(p.Remainder));
            Offset = value < 0.01 ? 0 : Math.CopySign(value, distance);
            next = now + FrameInterval;
        }
        return Offset == 0 ? Timeout.Infinite : (int)(next - now);
    }
}
