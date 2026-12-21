namespace Nagi.Neovim;

readonly record struct MouseCell(int Grid, int Row, int Column);

// The RPC reader owns the live grids. AppKit only sees completed layouts.
sealed class MouseLayout
{
    readonly record struct Region(int Id, int Left, int Top, int Columns, int Rows,
        int Width, int Height, double Scale, bool Enabled, WindowGrid.Hit[] Hits)
    {
        public Region(WindowGrid layer) : this(layer.Id, layer.Left, layer.Top, layer.Columns,
            layer.Rows, layer.Width, layer.Height, layer.Scale, layer.MouseEnabled, layer.Hits) { }
    }

    volatile Region[] regions = [];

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
            foreach (var hit in r.Hits)
            {
                if (hit.Row > row) break;
                if (hit.Row == row && col >= hit.Start && col < hit.End) { target = hit; break; }
            }
            return new(r.Id, row, col);
        }
        // Separators, status lines and command area use screen coordinates.
        return new(0, (int)y, (int)x);
    }
}
