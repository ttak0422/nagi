using MessagePack;

namespace Nagi.Neovim;

sealed partial class Grid
{
    readonly Dictionary<int, WindowGrid> windows = [];
    readonly Dictionary<int, double> sizes = [];
    readonly List<WindowGrid> layers = [];
    bool layoutChanged;
    public Action<int, int, int>? ResizeGrid;
    public IReadOnlyList<WindowGrid> Layers => layers;
    public WindowGrid Root => windows[1];
    public ReadOnlySpan<WindowGrid> VisibleLayers => System.Runtime.InteropServices.CollectionsMarshal.AsSpan(layers);
    public int CursorGrid { get; private set; } = 1;
    public int LocalX { get; private set; }
    public int LocalY { get; private set; }
    public double? FontSize(int window) => sizes.TryGetValue(window, out var size) ? size : null;

    public void ResetViewport(int window)
    {
        foreach (var layer in layers)
        {
            if (layer.Window != window) continue;
            ResetSmear(layer);
            if (layer.ScrollOffset != 0) layer.DamageViewport(Dirty);
            layer.Viewport.Reset(newBuffer: true);
        }
    }

    // WinClosed precedes grid destruction. Do not resize a closing grid.
    public void ForgetWindow(int window)
    {
        sizes.Remove(window);
        foreach (var layer in layers)
            if (layer.Window == window) layer.Requested = default;
    }

    public void SetFontSize(int window, double? points)
    {
        if (window <= 0 || points is double size && !(size is >= 1 and <= 128)) return;
        if (points == FontSize(window)) return;
        if (points.HasValue) sizes[window] = points.Value;
        else sizes.Remove(window);
        foreach (var layer in layers)
        {
            if (layer.Window != window) continue;
            layer.Viewport.Reset();
            layer.Damage(Dirty);
        }
        if (!updating) Flush();
    }

    // Width can change without a single grid cell changing. Let the next
    // redraw or RPC tick flush these rows together with any layout changes.
    public void DamagePreview(int token)
    {
        foreach (var layer in layers)
            foreach (var hit in layer.Hits)
                if (hit.Preview == token) layer.Damage(Dirty, hit.Row, hit.Row + 1);
    }

    WindowGrid Get(int id)
    {
        if (!windows.TryGetValue(id, out var layer)) windows.Add(id, layer = new(id));
        return layer;
    }

    // Window handles are MessagePack extension objects containing an encoded integer.
    static int ReadWindow(ref MessagePackReader r)
    {
        if (r.NextMessagePackType == MessagePackType.Extension) r.ReadExtHeader();
        return r.ReadInt32();
    }

    void Resize(int id, int width, int height)
    {
        var layer = Get(id);
        if (layer.Width != width || layer.Height != height)
        {
            if (id == 1) StopSmear(reset: true);
            else ResetSmear(layer);
        }
        layer.Damage(Dirty);
        layer.Resize(width, height);
        if (id == 1)
        {
            layer.Visible = true;
            Width = layer.Columns = width;
            Height = layer.Rows = height;
            Cells = new Cell[checked(width * height)];
            Dirty = new bool[height];
        }
        else if (layer.Floating) FloatBounds(layer);
        layer.Damage(Dirty);
    }

    void Position(ref MessagePackReader r, bool floating)
    {
        var layer = Get(r.ReadInt32());
        layer.Damage(Dirty);
        var old = (layer.Window, layer.Floating, layer.Left, layer.Top, layer.Columns, layer.Rows);
        layer.Window = ReadWindow(ref r);
        layer.Floating = floating;
        if (floating)
        {
            // Use the editor's resolved screen coordinates and composition order.
            for (int i = 0; i < 4; i++) r.Skip();
            layer.MouseEnabled = r.ReadBoolean();
            r.Skip(); // zindex
            layer.Order = r.ReadInt32();
            layer.Top = r.ReadInt32();
            layer.Left = r.ReadInt32();
            FloatBounds(layer);
        }
        else
        {
            layer.MouseEnabled = true;
            layer.Order = -1;
            layer.Top = r.ReadInt32();
            layer.Left = r.ReadInt32();
            layer.Columns = r.ReadInt32();
            layer.Rows = r.ReadInt32();
        }
        if (layer.Visible && old != (layer.Window, layer.Floating, layer.Left, layer.Top, layer.Columns, layer.Rows))
        {
            ResetSmear(layer);
            layer.Viewport.Reset(newBuffer: old.Window != layer.Window);
        }
        Show(layer);
    }

    static void FloatBounds(WindowGrid layer)
    {
        layer.Columns = (int)Math.Ceiling(layer.Width * layer.Scale);
        layer.Rows = (int)Math.Ceiling(layer.Height * layer.Scale);
    }

    void MessagePosition(ref MessagePackReader r)
    {
        int id = r.ReadInt32(), top = r.ReadInt32();
        r.Skip(); r.Skip(); r.Skip();
        int order = r.ReadInt32();
        if (id == 0) return;
        var layer = Get(id);
        layer.Damage(Dirty);
        layer.Floating = true;
        layer.MouseEnabled = false;
        layer.Top = top;
        layer.Order = order;
        FloatBounds(layer);
        Show(layer);
    }

    void Show(WindowGrid layer)
    {
        if (!layer.Visible) layers.Add(layer);
        layer.Visible = true;
        layer.Damage(Dirty);
        layoutChanged = true;
    }

    void Hide(int id, string reason)
    {
        if (!windows.TryGetValue(id, out var layer)) return;
        // A closing float sends win_close and grid_destroy before the return
        // cursor in the same redraw. A tab switch sends win_hide instead.
        if (!layer.Floating || reason == "win_hide") ResetSmear(layer);
        layer.Damage(Dirty);
        layer.Viewport.Reset();
        layer.Visible = false;
        layers.Remove(layer);
        if (reason == "grid_destroy") windows.Remove(id);
    }

    void DamageCursor()
    {
        if (windows.TryGetValue(CursorGrid, out var layer))
        {
            bool heading = (uint)LocalY < layer.Height && (uint)LocalX < layer.Width &&
                styles.TryGetValue(layer[LocalY][LocalX].Style, out var style) && style.Decoration is >= 1 and <= 6;
            layer.Damage(Dirty, LocalY, LocalY + (heading ? 2 : 1));
        }
    }

    // Compose ordinary splits in root cells. Zoomed grids and overlays are
    // painted directly into the same bitmap with their own clipped transforms.
    public void Compose(double baseSize)
    {
        if (layoutChanged)
        {
            layers.Sort(static (a, b) => a.Order.CompareTo(b.Order));
            layoutChanged = false;
        }
        foreach (var layer in layers)
        {
            layer.UpdateHits(styles);
            layer.UpdateFrame(styles, Dirty);
            double scale = (FontSize(layer.Window) ?? baseSize) / baseSize;
            if (scale != layer.Scale)
            {
                layer.Damage(Dirty);
                layer.Scale = scale;
                if (layer.Floating) FloatBounds(layer);
                layer.Damage(Dirty);
            }
            // Floats retain their configured cell count, including borders.
            // (0, 0) hands future resizes back to the editor.
            (int width, int height) target = layer.Floating || scale == 1 ? default :
                (Math.Max(1, (int)(layer.Columns / scale)), Math.Max(1, (int)(layer.Rows / scale)));
            if (target != layer.Requested)
            {
                layer.Requested = target;
                ResizeGrid?.Invoke(layer.Id, target.width, target.height);
            }
        }
        if (windows.TryGetValue(CursorGrid, out var cursor))
        {
            X = cursor.ScreenColumn(LocalX);
            Y = cursor.ScreenRow(LocalY);
        }
        var root = windows[1];
        for (int y = 0; y < Height; y++)
        {
            if (!Dirty[y]) continue;
            var row = this[y];
            root[y].CopyTo(row);
            foreach (var layer in layers)
            {
                if (layer.Separate) continue;
                int local = y - layer.Top;
                int count = Math.Min(Width - layer.Left, Math.Min(layer.Columns, layer.Width));
                if ((uint)local < Math.Min(layer.Rows, layer.Height) && count > 0)
                    layer[local][..count].CopyTo(row[layer.Left..]);
            }
        }
    }
}
