using MessagePack;

namespace Nagi.Neovim;

// The outer rectangle uses root cells. Buffer dimensions use this window's cells.
sealed class WindowGrid(int id)
{
    public int Id => id;
    public int Window, Left, Top, Columns, Rows, Order;
    public bool Visible, Floating, MouseEnabled = true;
    public int Width, Height;
    public double Scale = 1;
    public bool Separate => Floating || Scale != 1;
    public (int Width, int Height) Requested;
    Cell[] cells = [];
    public readonly record struct Hit(int Row, int Start, int End, int Tag = 0, int Preview = 0);
    public Hit[] Hits { get; private set; } = [];
    bool hitsChanged;
    List<Hit>? scratch;

    static bool ClickableTag(int decoration) => decoration >= 128 && (decoration & 64) != 0;

    // Match drawPreview's token[:slice:count] and ignore clipped slice headers.
    static int PreviewToken(ReadOnlySpan<Cell> cells)
    {
        Span<int> fields = stackalloc int[] { 0, 0, 0 };
        int field = 0;
        while (!cells.IsEmpty && cells[^1].Text == " ") cells = cells[..^1];
        foreach (var cell in cells)
        {
            if (cell.Text == ":" && field < 2) { field++; continue; }
            if (cell.Text is not [>= '0' and <= '9'] || fields[field] > 10000000) return 0;
            fields[field] = fields[field] * 10 + cell.Text[0] - '0';
        }
        if (field != 0 && (field != 2 || fields[1] >= fields[2] || fields[2] > 65535)) return 0;
        return fields[0];
    }

    // Only windows containing interactive labels or previews need a hit map.
    public void UpdateHits(Dictionary<int, Style> styles)
    {
        if (!hitsChanged) return;
        hitsChanged = false;
        var hits = scratch ??= [];
        hits.Clear();
        for (int y = 0; y < Height; y++)
        {
            var row = this[y];
            for (int x = 0; x < Width;)
            {
                int start = x, style = row[x++].Style;
                while (x < Width && row[x].Style == style) x++;
                if (!styles.TryGetValue(style, out var s)) continue;
                if (ClickableTag(s.Decoration))
                    hits.Add(new(y, start, x, Tag: s.Decoration >> 7));
                else if (s.Decoration == 16)
                {
                    // Selection highlights can split a single preview into several styles.
                    while (x < Width && styles.TryGetValue(row[x].Style, out var next) && next.Decoration == 16) x++;
                    int token = PreviewToken(row[start..x]);
                    if (token > 0) hits.Add(new(y, start, x, Preview: token));
                }
            }
        }
        if (!System.Runtime.InteropServices.CollectionsMarshal.AsSpan(hits).SequenceEqual(Hits))
            Hits = hits.ToArray();
    }
    public Span<Cell> this[int row] => cells.AsSpan(row * Width, Width);

    public void Resize(int width, int height)
    {
        if (width == Width && height == Height) return;
        // A resize may be followed only by updates for newly exposed cells.
        var next = new Cell[checked(width * height)];
        int count = Math.Min(Width, width);
        for (int y = 0; y < Math.Min(Height, height); y++)
            this[y][..count].CopyTo(next.AsSpan(y * width));
        Width = width;
        Height = height;
        cells = next;
        hitsChanged |= Hits.Length != 0;
    }

    public void Clear()
    {
        Array.Clear(cells);
        Hits = [];
        hitsChanged = false;
    }

    public int ScreenRow(int row) => Top + (int)Math.Floor(row * Scale);
    public int ScreenColumn(int col) => Left + (int)Math.Floor(col * Scale);

    public void Damage(bool[] dirty, int start = 0, int? end = null)
    {
        if (!Visible) return;
        int first = Math.Max(0, ScreenRow(start));
        int last = Math.Min(dirty.Length, Top + (end.HasValue ? (int)Math.Ceiling(end.Value * Scale) : Rows));
        if (last > first) dirty.AsSpan(first, last - first).Fill(true);
    }

    public void Line(ref MessagePackReader r, bool[] dirty, Dictionary<int, Style> styles)
    {
        int row = r.ReadInt32(), col = r.ReadInt32(), style = 0;
        Damage(dirty, row, row + 1);
        if (!hitsChanged)
            foreach (var hit in Hits)
                if (hit.Row == row) { hitsChanged = true; break; }
        var line = this[row];
        for (int count = r.ReadArrayHeader(); count > 0; count--)
        {
            int n = r.ReadArrayHeader();
            var text = r.ReadString();
            if (n >= 2)
            {
                style = r.ReadInt32();
                if (styles.TryGetValue(style, out var s))
                {
                    if (s.Decoration == 16 || ClickableTag(s.Decoration)) hitsChanged = true;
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
        hitsChanged |= Hits.Length != 0;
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
