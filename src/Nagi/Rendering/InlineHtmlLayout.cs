using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.Rendering;

// Root cells. The full frame stays fixed as its visible interval scrolls past a split edge.
[StructLayout(LayoutKind.Sequential)]
readonly record struct InlineHtmlFrame(int Token, double X, double Y, double Width, double Height,
    double ClipTop, double ClipBottom);

sealed class InlineHtmlLayout
{
    List<InlineHtmlFrame> current = [], next = [];
    readonly Dictionary<int, int> indices = [];
    bool crt;
    public ReadOnlySpan<InlineHtmlFrame> Frames => CollectionsMarshal.AsSpan(current);

    public bool Update(Grid grid, bool repaint)
    {
        // CRT can switch on or off without invalidating the underlying bitmap.
        if (!repaint && crt == grid.Crt.Enabled) return false;
        crt = grid.Crt.Enabled;
        next.Clear();
        indices.Clear();
        if (!crt)
        {
            var layers = grid.VisibleLayers;
            for (int i = 0; i < layers.Length; i++)
            {
                var layer = layers[i];
                if (layer.Window == 0 || layer.ScrollOffset != 0 || layer.Hits.Length == 0) continue;
                Collect(grid, layer, layers[(i + 1)..]);
            }
        }
        if (Frames.SequenceEqual(CollectionsMarshal.AsSpan(next))) return false;
        (current, next) = (next, current);
        return true;
    }

    void Collect(Grid grid, WindowGrid layer, ReadOnlySpan<WindowGrid> above)
    {
        double scale = layer.Scale;
        var m = layer.Viewport.Margins;
        var hits = layer.Hits;
        for (int i = 0; i < hits.Length; i++)
        {
            var first = hits[i];
            if (first.Preview == 0) continue;
            // A wrapped line or another decoration can interrupt the slices.
            // Never extend the web view over a gap in the actual grid.
            int end = first.Row + 1;
            while (i + 1 < hits.Length)
            {
                var hit = hits[i + 1];
                if (hit.Preview == 0) { i++; continue; }
                if (hit.Row != end || hit.Preview != first.Preview || hit.Count != first.Count ||
                    hit.Start != first.Start || hit.End != first.End || hit.Slice != first.Slice + end - first.Row) break;
                i++;
                end++;
            }

            double left = layer.Left + first.Start * scale;
            double right = layer.Left + first.End * scale;
            // Horizontal clipping would reflow the page. Keep the bitmap during a pending resize.
            if (first.Start < m.Left || first.End > layer.Width - m.Right || left < 0 ||
                right > Math.Min(grid.Width, layer.Left + layer.Columns)) continue;
            double top = Math.Max(0, layer.Top + Math.Max(first.Row, m.Top) * scale);
            double bottom = Math.Min(Math.Min(grid.Height, layer.Top + layer.Rows),
                layer.Top + Math.Min(end, layer.Height - m.Bottom) * scale);
            if (bottom <= top || Covered(above, left, top, right, bottom)) continue;

            InlineHtmlFrame frame = new(first.Preview, left, layer.Top + (first.Row - first.Slice) * scale,
                right - left, first.Count * scale, top, bottom);
            // A token owns one native view. Leave other fragments as ordinary preview slices.
            if (indices.TryGetValue(first.Preview, out int index))
            {
                var previous = next[index];
                if (bottom - top > previous.ClipBottom - previous.ClipTop) next[index] = frame;
            }
            else
            {
                indices.Add(first.Preview, next.Count);
                next.Add(frame);
            }
        }
    }

    static bool Covered(ReadOnlySpan<WindowGrid> above, double left, double top, double right, double bottom)
    {
        // Neovim floats and the message grid are painted into the Metal surface, below AppKit.
        foreach (var layer in above)
        {
            int pad = layer.FrameOutset;
            if (layer.Columns > 0 && layer.Rows > 0 &&
                left < layer.Left + layer.Columns + pad && right > layer.Left - pad &&
                top < layer.Top + layer.Rows + pad && bottom > layer.Top - pad) return true;
        }
        return false;
    }
}
