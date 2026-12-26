using Nagi.Configuration;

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
    int topLine = -1, anchorShift;
    int? lineCount;
    long delta, next, notchTime;
    double distance, notchRows;
    readonly record struct Motion(long Start, int Duration, double Rows);
    readonly List<Motion> motions = [];
    ScrollEasing easing;
    int firstChanged = int.MaxValue, endChanged;
    public double Offset { get; private set; }
    public Insets Margins { get; private set; }

    public void Damage(int first, int end)
    {
        firstChanged = Math.Min(firstChanged, first);
        endChanged = Math.Max(endChanged, end);
    }

    public void Stop()
    {
        motions.Clear();
        Offset = 0;
    }

    public void Reset(bool newBuffer = false)
    {
        if (newBuffer) lineCount = null;
        topLine = -1;
        anchorShift = 0;
        delta = 0;
        Stop();
        rows = [];
    }

    public void SetMargins(Insets value)
    {
        Margins = value;
        Reset();
    }

    // win_viewport measures from the previous topline using the *new* layout.
    // Moving virtual lines above that anchor moves the measuring point too.
    public void ShiftAnchor(int row, int shift)
    {
        if (row == topLine) anchorShift += shift;
    }

    public int Move(int count, int change, int top = 0)
    {
        change += anchorShift;
        topLine = top;
        anchorShift = 0;
        // Editing lines above a window also changes its topline.
        if (lineCount != count)
        {
            delta = 0;
            Stop();
            Damage(0, int.MaxValue);
        }
        else delta += change;
        lineCount = count;
        return change;
    }

    int Index(int y) => (origin + (y - Margins.Top) * width + rows.Length) % rows.Length;
    public ReadOnlySpan<Cell> Row(int y) => rows.AsSpan(Index(y), width);

    public void Commit(int columns, int height, ReadOnlySpan<Cell> cells, long now, Trackpad? input, ScrollSettings settings)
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
            int limit = Math.Min(visible - 1, settings.MaxLines ?? int.MaxValue);
            double remaining = Offset + delta;
            if (Math.Abs(delta) >= visible || limit == 0 || settings.Duration == 0 || remaining == 0)
                Stop();
            else
            {
                // Rebase on reversal or when the outgoing rows exceed the available history.
                if (Math.Sign(delta) != Math.Sign(Offset) || Math.Abs(remaining) > limit)
                    motions.Clear();
                Offset = Math.Clamp(remaining, -limit, limit);
                origin = Index(first + (int)delta);
                notchRows = 0;
                if (input is { } p && p.Grid == id && now - p.Time < 75 &&
                    Math.Sign(p.Steps) == Math.Sign(delta) && Math.Sign(delta) == Math.Sign(Offset))
                {
                    notchTime = p.Time;
                    notchRows = Math.Min(Math.Abs(Offset), Math.Abs((double)delta / p.Steps));
                }
                easing = settings.Easing;
                int duration = settings.Milliseconds(Offset, notchRows > 0);
                distance = Offset;
                // Keep each input's elapsed time. Restarting an ease-in curve on
                // every trackpad event would stall the viewport until release.
                double amount = motions.Count == 0 ? Math.Abs(Offset) : Math.Abs(delta);
                long start = now - FrameInterval / 2;
                if (motions.Count > 0 && motions[^1].Start == start)
                    motions[^1] = new(start, duration, motions[^1].Rows + amount);
                else
                    motions.Add(new(start, duration, amount));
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
            double value = 0;
            int active = 0;
            for (int i = 0; i < motions.Count; i++)
            {
                var m = motions[i];
                double t = (now - m.Start) / (double)m.Duration;
                if (t >= (easing.IsSpring ? 2.5 : 1)) continue;
                value += m.Rows * (1 - easing.Progress(t));
                motions[active++] = m;
            }
            motions.RemoveRange(active, motions.Count - active);
            double remaining = Math.Min(Math.Abs(Offset), value);
            // The fractional tail applies to just the last confirmed notch,
            // never to a whole swipe or to a predicted row past EOF.
            if (notchRows > 0 && input is { } p && p.Grid == id && p.Time == notchTime &&
                Math.Sign(p.Remainder) == Math.Sign(distance))
                remaining = Math.Min(remaining, Math.Abs(distance) - notchRows * Math.Abs(p.Remainder));
            if (remaining < 0.01) Stop();
            else
            {
                // The trackpad can outrun the curve. Remove the consumed
                // distance so a new notch never waits for old motion to catch up.
                if (remaining < value)
                    for (int i = 0; i < active; i++)
                        motions[i] = motions[i] with { Rows = motions[i].Rows * (remaining / value) };
                Offset = Math.CopySign(remaining, distance);
            }
            next = now + FrameInterval;
        }
        return Offset == 0 ? Timeout.Infinite : (int)(next - now);
    }
}
