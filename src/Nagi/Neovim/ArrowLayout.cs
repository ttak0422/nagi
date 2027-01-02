using System.Runtime.InteropServices;
using System.Text;
using MessagePack;

namespace Nagi.Neovim;

// The definition changes only on a Lua update. Text positions move with the
// grid, while AppKit owns the current transforms of images and PDF pages.
enum AnchorKind { Auto, Text, Image, Pdf }
[StructLayout(LayoutKind.Sequential)]
readonly record struct ArrowEnd(AnchorKind Kind, int Id, double X = 0, double Y = 0, int End = 0);
[StructLayout(LayoutKind.Sequential)]
readonly record struct Arrow(ArrowEnd From, ArrowEnd To, int Color, int LabelLength);

sealed partial class UiEvents
{
    static ArrowEnd ReadEnd(ref MessagePackReader r, bool optional)
    {
        if (r.NextMessagePackType != MessagePackType.Array) throw new FormatException();
        int count = r.ReadArrayHeader();
        if (count == 0 && optional) return default;
        if (count is < 3 or > 5) throw new FormatException();
        var kind = (AnchorKind)Count(ref r);
        int id = Count(ref r);
        if (id == 0) throw new FormatException();
        if (kind == AnchorKind.Text && count == 3) return new(kind, id, Count(ref r));
        if (kind == AnchorKind.Image && count == 4)
        {
            double u = Number(ref r), v = Number(ref r);
            if (u is >= 0 and <= 1 && v is >= 0 and <= 1) return new(kind, id, u, v);
        }
        if (kind == AnchorKind.Pdf && count == 5)
        {
            int row = Count(ref r), start = Count(ref r), end = Count(ref r);
            if (start < end) return new(kind, id, row, start, end);
        }
        throw new FormatException();
    }

    void ReplaceArrows(ref MessagePackReader r)
    {
        try
        {
            int count = r.ReadArrayHeader();
            var arrows = new Arrow[count];
            var labels = new StringBuilder();
            for (int i = 0; i < count; i++)
            {
                ArrayOf(ref r, 4);
                var from = ReadEnd(ref r, optional: true);
                var to = ReadEnd(ref r, optional: false);
                int color = Count(ref r);
                if (color > 0xffffff || r.NextMessagePackType != MessagePackType.String) return;
                string label = r.ReadString()!;
                labels.Append(label);
                arrows[i] = new(from, to, color, label.Length);
            }
            grid.Arrows.Replace(arrows, labels.ToString(), grid.Background);
            // Clearing and re-adding the same range in one Lua callback can
            // leave every grid cell unchanged. No repaint follows in that case.
            grid.LayoutArrows();
        }
        catch (FormatException) { /* Keep the previous complete set. */ }
    }
}

sealed unsafe partial class ArrowLayout
{
    // Top-down root grid cells, before the editor's padding and pixel scale.
    [StructLayout(LayoutKind.Sequential)]
    readonly record struct Span(int Slot, int Window, double X, double Y, double Width, double Height);

    [LibraryImport("MacView")]
    private static partial void replaceArrows(Arrow* arrows, int count, char* labels, int background);
    [LibraryImport("MacView")]
    private static partial void positionArrows(Span* spans, int count, int background);

    readonly List<Span> spans = [];
    Span[] previous = [];
    int background;
    bool hasText;
    public bool Active { get; private set; }

    public void Replace(Arrow[] arrows, string labels, int color)
    {
        Active = arrows.Length > 0;
        hasText = arrows.Any(a => a.From.Kind == AnchorKind.Text || a.To.Kind == AnchorKind.Text);
        background = color;
        if (!Active) previous = [];
        fixed (Arrow* data = arrows)
        fixed (char* text = labels)
            replaceArrows(data, arrows.Length, text, color);
    }

    public void Layout(ReadOnlySpan<WindowGrid> layers, Dictionary<int, Style> styles, int color)
    {
        if (!Active) return;
        spans.Clear();
        foreach (var layer in layers)
        {
            if (layer.Floating)
            {
                // Reserve Neovim popups, which are painted into the Metal surface.
                if (layer.Columns > 0 && layer.Rows > 0)
                    spans.Add(new(0, layer.Window, layer.Left, layer.Top, layer.Columns, layer.Rows));
                continue;
            }
            if (!hasText || layer.ChangingBuffer) continue;
            var m = layer.Viewport.Margins;
            double offset = layer.ScrollOffset;
            int bottom = layer.Height - m.Bottom;
            if (layer.Anchors != null)
                foreach (var anchor in layer.Anchors) Add(layer, anchor);

            // Only outgoing rows are missing from the destination's cached spans.
            if (offset == 0) continue;
            int first = offset > 0 ? (int)Math.Floor(m.Top - offset) : bottom;
            int end = offset > 0 ? m.Top : (int)Math.Ceiling(bottom - offset);
            for (int y = first; y < end; y++)
            {
                var row = layer.Viewport.Row(y);
                for (int x = 0; x < row.Length;)
                {
                    int start = x, style = row[x++].Style;
                    while (x < row.Length && row[x].Style == style) x++;
                    if (styles.TryGetValue(style, out var s) && s.Anchors != null)
                        foreach (int slot in s.Anchors) Add(layer, new(slot, y, start, x));
                }
            }
        }
        var next = CollectionsMarshal.AsSpan(spans);
        if (color == background && next.SequenceEqual(previous)) return;
        background = color;
        if (previous.Length != next.Length) previous = new Span[next.Length];
        next.CopyTo(previous);
        fixed (Span* data = next) positionArrows(data, next.Length, color);
    }

    void Add(WindowGrid layer, WindowGrid.Anchor anchor)
    {
        var m = layer.Viewport.Margins;
        double z = layer.Scale, row = anchor.Row + layer.ScrollOffset;
        if (row + .5 < m.Top || row + .5 >= layer.Height - m.Bottom || (row + .5)*z >= layer.Rows) return;
        double left = Math.Max(m.Left, anchor.Start)*z;
        double right = Math.Min(layer.Columns, Math.Min(layer.Width - m.Right, anchor.End)*z);
        if (right > left)
            spans.Add(new(anchor.Slot, layer.Window, layer.Left + left, layer.Top + row*z, right - left, z));
    }
}
