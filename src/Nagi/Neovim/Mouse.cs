namespace Nagi.Neovim;

readonly record struct MouseCell(int Grid, int Row, int Column, bool Outgoing = false);
sealed record Trackpad(int Grid, int Steps, double Remainder, long Time);

// The RPC reader owns the live grids. AppKit only sees completed layouts.
sealed class MouseLayout
{
    readonly record struct Region(int Id, int Window, int Left, int Top, int Columns, int Rows,
        int Width, int Height, double Scale, bool Enabled, WindowGrid.Hit[] Hits, Insets Margins, double Offset)
    {
        public Region(WindowGrid layer) : this(layer.Id, layer.Window, layer.Left, layer.Top, layer.Columns,
            layer.Rows, layer.Width, layer.Height, layer.Scale, layer.MouseEnabled, layer.Hits,
            layer.Viewport.Margins, layer.ScrollOffset) { }

        public WindowGrid.Hit HitAt(int row, int col)
        {
            foreach (var hit in Hits)
            {
                if (hit.Row > row) break;
                if (hit.Row == row && col >= hit.Start && col < hit.End) return hit;
            }
            return default;
        }
    }

    volatile Region[] regions = [];
    public volatile Trackpad? Trackpad;

    public void SampleTrackpad(double x, double y, int steps, double remainder)
    {
        int id = Locate(x, y).Grid;
        // Only an actual notch can initiate motion. Sub-cell events refine
        // that notch without renewing its timestamp or sending editor input.
        Trackpad = steps == 0 && Trackpad is { } last && last.Grid == id
            ? last with { Remainder = remainder }
            : new(id, steps, remainder, Environment.TickCount64);
    }

    public void Publish(ReadOnlySpan<WindowGrid> layers)
    {
        var previous = regions;
        if (previous.Length == layers.Length)
        {
            int i = 0;
            while (i < layers.Length && previous[i] == new Region(layers[i])) i++;
            if (i == layers.Length) return;
        }
        var next = new Region[layers.Length];
        for (int i = 0; i < next.Length; i++) next[i] = new Region(layers[i]);
        regions = next;
    }

    public MouseCell Locate(double x, double y) => Locate(x, y, out _);

    // getmousepos() already reports cells relative to the target window.
    public int PreviewAt(int window, int row, int col)
    {
        foreach (var region in regions)
            if (region.Enabled && region.Window == window) return region.HitAt(row, col).Preview;
        return 0;
    }

    public MouseCell Locate(double x, double y, out WindowGrid.Hit target)
    {
        target = default;
        var snapshot = regions;
        for (int i = snapshot.Length - 1; i >= 0; i--)
        {
            ref readonly var r = ref snapshot[i];
            double dx = x - r.Left, dy = y - r.Top;
            if (!r.Enabled || dx < 0 || dy < 0 || dx >= r.Columns || dy >= r.Rows ||
                r.Width == 0 || r.Height == 0) continue;
            int row = Math.Min((int)(dy / r.Scale), r.Height - 1);
            int col = Math.Min((int)(dx / r.Scale), r.Width - 1);
            var m = r.Margins;
            if (r.Offset != 0 && row >= m.Top && row < r.Height - m.Bottom &&
                col >= m.Left && col < r.Width - m.Right)
            {
                row = (int)Math.Floor(dy / r.Scale - r.Offset);
                // An outgoing row no longer has a corresponding Neovim cell.
                if (row < m.Top || row >= r.Height - m.Bottom)
                    return new(r.Id, Math.Clamp(row, m.Top, r.Height - m.Bottom - 1), col, Outgoing: true);
            }
            target = r.HitAt(row, col);
            return new(r.Id, row, col);
        }
        // Separators, status lines and command area use screen coordinates.
        return new(0, (int)y, (int)x);
    }
}
