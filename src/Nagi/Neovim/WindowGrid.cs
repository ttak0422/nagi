using MessagePack;
using Nagi.Configuration;

namespace Nagi.Neovim;

// Cells also covers borderless floats and borders drawn by plugins.
enum FrameKind { Cells, Single, Rounded, Bold, Double, Solid, Shadow }
readonly record struct FloatFrame(FrameKind Kind, int Style, int Through = -1);

// The outer rectangle uses root cells. Buffer dimensions use this window's cells.
sealed class WindowGrid(int id)
{
    public int Id => id;
    public int Window, Left, Top, Columns, Rows, Order;
    public bool Visible, Floating, ChangingBuffer, MouseEnabled = true;
    public int Width, Height;
    public double Scale = 1;
    public bool Separate => Floating || Scale != 1;
    public readonly Viewport Viewport = new(id);
    public double ScrollOffset => Viewport.Offset;
    public void CommitViewport(long now, Trackpad? input, ScrollSettings settings = default) =>
        Viewport.Commit(Width, Height, cells, now, input, settings);
    public void DamageViewport(bool[] dirty) => Damage(dirty, Viewport.Margins.Top, Height - Viewport.Margins.Bottom);
    public FloatFrame Frame { get; private set; }
    // 'shadow' reserves its own column and row. Other frames cast a shadow outside.
    public int FrameOutset => Frame.Kind is FrameKind.Cells or FrameKind.Shadow ? 0 : 1;
    enum Margins { Other, Full, RightBottom }
    Margins margins;
    public (int Width, int Height) Requested;
    Cell[] cells = [];
    public readonly record struct Hit(int Row, int Start, int End, int Tag = 0, int Preview = 0,
        int Slice = 0, int Count = 0);
    public Hit[] Hits { get; private set; } = [];
    public readonly record struct Anchor(int Slot, int Row, int Start, int End);
    public List<Anchor>? Anchors { get; private set; }
    bool HasRanges => Hits.Length != 0 || Anchors is { Count: > 0 };
    bool hitsChanged;
    List<Hit>? scratch;

    static bool ClickableTag(int decoration) => decoration >= 128 && (decoration & 64) != 0;

    // Match drawPreview's token[:slice:count] and ignore clipped slice headers.
    static (int Token, int Slice, int Count) ReadPreview(ReadOnlySpan<Cell> cells)
    {
        Span<int> fields = stackalloc int[] { 0, 0, 0 };
        int field = 0;
        while (!cells.IsEmpty && cells[^1].Text == " ") cells = cells[..^1];
        foreach (var cell in cells)
        {
            if (cell.Text == ":" && field < 2) { field++; continue; }
            if (cell.Text is not [>= '0' and <= '9'] || fields[field] > 10000000) return default;
            fields[field] = fields[field] * 10 + cell.Text[0] - '0';
        }
        if (field == 0) return (fields[0], 0, 1);
        if (field != 2 || fields[1] >= fields[2] || fields[2] > 65535) return default;
        return (fields[0], fields[1], fields[2]);
    }

    // Share the scan of styled runs. Arrow anchors never receive mouse hits.
    public void UpdateHits(Dictionary<int, Style> styles)
    {
        if (!hitsChanged) return;
        hitsChanged = false;
        var hits = scratch ??= [];
        hits.Clear();
        Anchors?.Clear();
        for (int y = 0; y < Height; y++)
        {
            var row = this[y];
            for (int x = 0; x < Width;)
            {
                int start = x, style = row[x++].Style;
                while (x < Width && row[x].Style == style) x++;
                if (!styles.TryGetValue(style, out var s)) continue;
                if (s.Anchors != null)
                    foreach (int slot in s.Anchors) (Anchors ??= []).Add(new(slot, y, start, x));
                if (ClickableTag(s.Decoration))
                    hits.Add(new(y, start, x, Tag: s.Decoration >> 7));
                else if (s.Decoration == 16)
                {
                    // Selection highlights can split a single preview into several styles.
                    while (x < Width && styles.TryGetValue(row[x].Style, out var next) && next.Decoration == 16) x++;
                    var (token, slice, count) = ReadPreview(row[start..x]);
                    if (token > 0) hits.Add(new(y, start, x, Preview: token, Slice: slice, Count: count));
                }
            }
        }
        if (!System.Runtime.InteropServices.CollectionsMarshal.AsSpan(hits).SequenceEqual(Hits))
            Hits = hits.ToArray();
    }
    public Span<Cell> this[int row] => cells.AsSpan(row * Width, Width);

    public void SetMargins(int top, int bottom, int left, int right, bool[] dirty)
    {
        var insets = new Insets(top, bottom, left, right);
        if (insets == Viewport.Margins) return;
        Viewport.SetMargins(insets);
        // A winbar adds a second row inside the top border.
        margins = (top, bottom, left, right) switch
        {
            (>= 1, 1, 1, 1) => Margins.Full,
            (0 or 1, 1, 0, 1) => Margins.RightBottom,
            _ => Margins.Other
        };
        Damage(dirty);
    }

    static bool Label(Cell cell, Dictionary<int, Style> styles) =>
        cell.Style == 0 ? cell.Text != null : styles.TryGetValue(cell.Style, out var s) && s.Float == FloatRole.None;

    FloatFrame ShadowFrame(Dictionary<int, Style> styles)
    {
        var bottom = this[Height - 1];
        var corner = bottom[0];
        var shadow = bottom[^1];
        if (corner.Text != " " || shadow.Text != " " || this[0][^1] != corner ||
            !styles.TryGetValue(corner.Style, out var through) || through.Float != FloatRole.ShadowThrough ||
            !styles.TryGetValue(shadow.Style, out var shade) || shade.Float != FloatRole.Shadow) return default;
        for (int y = 1; y < Height - 1; y++)
            if (this[y][^1] != shadow) return default;
        for (int x = 1; x < Width - 1; x++)
            if (bottom[x] != shadow && !Label(bottom[x], styles)) return default;
        return new(FrameKind.Shadow, shadow.Style, corner.Style);
    }

    // Resolve the complete perimeter after all grid_line updates in this batch.
    // Keep partial borders, custom characters and per-side colors as ordinary cells.
    FloatFrame StandardFrame(Dictionary<int, Style> styles)
    {
        if (!Floating || margins == Margins.Other || Width < 2 || Height < 2) return default;
        if (margins == Margins.RightBottom) return ShadowFrame(styles);
        if (Width < 3 || Height < 3) return default;
        var top = this[0];
        var bottom = this[Height - 1];
        int id = top[0].Style;
        if (!styles.TryGetValue(id, out var style) || style.Float != FloatRole.Border) return default;
        var (kind, right, lowerLeft, lowerRight, horizontal, vertical) = top[0].Text switch
        {
            "┌" => (FrameKind.Single,  "┐", "└", "┘", "─", "│"),
            "╭" => (FrameKind.Rounded, "╮", "╰", "╯", "─", "│"),
            "┏" => (FrameKind.Bold,    "┓", "┗", "┛", "━", "┃"),
            "╔" => (FrameKind.Double,  "╗", "╚", "╝", "═", "║"),
            " " => (FrameKind.Solid,   " ", " ", " ", " ", " "),
            _ => default
        };
        if (kind == FrameKind.Cells || top[^1] != new Cell(right, id) ||
            bottom[0] != new Cell(lowerLeft, id) || bottom[^1] != new Cell(lowerRight, id)) return default;
        var side = new Cell(vertical, id);
        for (int y = 1; y < Height - 1; y++)
            if (this[y][0] != side || this[y][^1] != side) return default;

        // Title and footer cells have their own highlights, even for a literal '─'.
        bool Horizontal(Cell cell) => cell.Style == id ? cell.Text == horizontal : Label(cell, styles);
        for (int x = 1; x < Width - 1; x++)
            if (!Horizontal(top[x]) || !Horizontal(bottom[x])) return default;
        return new(kind, id);
    }

    public void UpdateFrame(Dictionary<int, Style> styles, bool[] dirty)
    {
        var frame = StandardFrame(styles);
        if (frame == Frame) return;
        Damage(dirty);
        Frame = frame;
        Damage(dirty);
    }

    public void Resize(int width, int height)
    {
        if (width == Width && height == Height) return;
        Viewport.Reset();
        // A resize may be followed only by updates for newly exposed cells.
        var next = new Cell[checked(width * height)];
        int count = Math.Min(Width, width);
        for (int y = 0; y < Math.Min(Height, height); y++)
            this[y][..count].CopyTo(next.AsSpan(y * width));
        Width = width;
        Height = height;
        cells = next;
        hitsChanged |= HasRanges;
    }

    public void Clear()
    {
        Viewport.Reset();
        Array.Clear(cells);
        Hits = [];
        Anchors?.Clear();
        hitsChanged = false;
    }

    public int ScreenRow(int row) => Top + (int)Math.Floor(row * Scale);
    public int ScreenColumn(int col) => Left + (int)Math.Floor(col * Scale);

    public void Damage(bool[] dirty, int start = 0, int? end = null)
    {
        if (!Visible) return;
        int outset = end.HasValue ? 0 : FrameOutset;
        int first = Math.Max(0, ScreenRow(start) - outset);
        int last = Math.Min(dirty.Length, Top + (end.HasValue ? (int)Math.Ceiling(end.Value * Scale) : Rows + outset));
        if (last > first) dirty.AsSpan(first, last - first).Fill(true);
    }

    // Neovim encodes single ASCII glyphs as one-byte fixstrs. Share just this
    // bounded alphabet; larger graphemes and wide-cell tails use the usual reader.
    static readonly string[] Ascii = Enumerable.Range(0, 128).Select(i => ((char)i).ToString()).ToArray();

    static string? ReadCellText(ref MessagePackReader r)
    {
        if (!r.TryPeek(out byte code) || code != MessagePackCode.MinFixStr + 1) return r.ReadString();
        Span<byte> token = stackalloc byte[2];
        r.ReadRaw(token);
        return token[1] < Ascii.Length ? Ascii[token[1]] : System.Text.Encoding.UTF8.GetString(token[1..]);
    }

    public void Line(ref MessagePackReader r, bool[] dirty, Dictionary<int, Style> styles)
    {
        int row = r.ReadInt32(), col = r.ReadInt32(), style = 0;
        Viewport.Damage(row, row + 1);
        Damage(dirty, row, row + 1);
        if (!hitsChanged)
            foreach (var hit in Hits)
                if (hit.Row == row) { hitsChanged = true; break; }
        if (!hitsChanged && Anchors != null)
            foreach (var anchor in Anchors)
                if (anchor.Row == row) { hitsChanged = true; break; }
        var line = this[row];
        for (int count = r.ReadArrayHeader(); count > 0; count--)
        {
            int n = r.ReadArrayHeader();
            var text = ReadCellText(ref r);
            if (n >= 2)
            {
                style = r.ReadInt32();
                if (styles.TryGetValue(style, out var s))
                {
                    if (s.Anchors != null || s.Decoration == 16 || ClickableTag(s.Decoration)) hitsChanged = true;
                    // Only the top row receives Visual updates from Neovim.
                    if (s.Decoration is >= 1 and <= 6 && row + 1 < Height)
                        Damage(dirty, row + 1, row + 2);
                }
            }
            int repeat = n >= 3 ? r.ReadInt32() : 1;
            line.Slice(col, repeat).Fill(new(text, style));
            col += repeat;
            for (int i = 3; i < n; i++) r.Skip();
        }
    }

    public void Scroll(int top, int bottom, int left, int right, int rows)
    {
        Viewport.Damage(top, bottom);
        hitsChanged |= HasRanges;
        for (int i = 0; i < bottom - top; i++)
        {
            int y = rows > 0 ? top + i : bottom - 1 - i;
            int from = y + rows;
            var dst = this[y][left..right];
            if (from >= top && from < bottom) this[from][left..right].CopyTo(dst);
            else dst.Clear();
        }
    }
}
