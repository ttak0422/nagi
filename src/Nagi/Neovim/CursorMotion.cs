using Nagi.Configuration;

namespace Nagi.Neovim;

// The ordinary cursor is already at the destination. Only its trailing edge
// needs a clock, independent of text damage and the cursor's blink deadline.
sealed class CursorMotion
{
    const int FrameInterval = 8;
    public readonly record struct Position(double X, double Y, double Width);
    public Position Tail { get; private set; }
    public (int Grid, int X, int Y, int Width) Target { get; private set; }
    public int OriginGrid { get; private set; }
    public long Next { get; private set; } = long.MaxValue;
    public bool Active => Next != long.MaxValue;
    Position origin;
    long start;
    int duration;
    double phase, initialRemaining;
    ScrollEasing easing;

    double Time(long now) => phase + (1 - phase) * (now - start) / duration;

    public void Stop(bool reset = false)
    {
        if (reset) Target = default;
        Tail = new(Target.X, Target.Y, Target.Width);
        Next = long.MaxValue;
    }

    public void Move(int grid, int x, int y, int width, long now, CursorSettings settings, ScrollEasing scroll)
    {
        if (Target == (grid, x, y, width)) return;
        // Sample the current motion even on input faster than the frame rate.
        if (Active) Advance(now);
        var previous = Target;
        Target = (grid, x, y, width);
        int dx = x - previous.X, dy = y - previous.Y;
        // Splits and floats share screen coordinates. Grid 1 is the root UI
        // (including the command line), and 0 means no previous cursor.
        bool sameCanvas = grid == previous.Grid || (grid > 1 && previous.Grid > 1);
        if (!sameCanvas || (dx == 0 && dy == 0) || !settings.Smear || settings.Duration == 0 ||
            Math.Max(Math.Abs(x - Tail.X), Math.Abs(y - Tail.Y)) < 0.01)
        {
            Stop();
            return;
        }
        // Repeating a slow ease-in must not keep the tail at its starting
        // cell. Continue along the curve, retaining at least its last quarter
        // for interpolation. A reversal starts a fresh curve at the same tail.
        var curve = settings.Easing ?? scroll;
        bool forward = dx * (previous.X - origin.X) + dy * (previous.Y - origin.Y) >= 0;
        phase = Active && forward && curve == easing && !curve.IsSpring ? Math.Min(0.75, Time(now)) : 0;
        easing = curve;
        initialRemaining = 1 - easing.Progress(phase);
        origin = Tail;
        // A second key in the destination can arrive while the tail is
        // still inside the float we just left.
        if (!Active || grid != previous.Grid) OriginGrid = previous.Grid;
        start = now;
        // A one-cell edit takes half the configured time. Larger jumps get
        // the full duration, regardless of the number of screen rows crossed.
        int distance = Math.Max(Math.Abs(dx), Math.Abs(dy));
        duration = (int)Math.Ceiling(settings.Duration * 1000 * Math.Min(1, 0.4 + distance / 10.0));
        Next = now + Math.Min(FrameInterval, duration);
    }

    public void Advance(long now)
    {
        if (!Active) return;
        double t = Time(now);
        if (t >= (easing.IsSpring ? 2.5 : 1))
        {
            Stop();
            return;
        }
        double remaining = (1 - easing.Progress(t)) / initialRemaining;
        double dx = (origin.X - Target.X) * remaining, dy = (origin.Y - Target.Y) * remaining;
        if (Math.Max(Math.Abs(dx), Math.Abs(dy)) < 0.01)
        {
            Stop();
            return;
        }
        Tail = new(Target.X + dx, Target.Y + dy, Target.Width + (origin.Width - Target.Width) * remaining);
        Next = easing.IsSpring ? now + FrameInterval : Math.Min(start + duration, now + FrameInterval);
    }
}
