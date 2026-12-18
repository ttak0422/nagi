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
    }

    public void Clear() => Array.Clear(cells);

    public int ScreenRow(int row) => Top + (int)Math.Floor(row * Scale);
    public int ScreenColumn(int col) => Left + (int)Math.Floor(col * Scale);

    public void Damage(bool[] dirty, int start = 0, int? end = null)
    {
        if (!Visible) return;
        int first = Math.Max(0, ScreenRow(start));
        int last = Math.Min(dirty.Length, Top + (end.HasValue ? (int)Math.Ceiling(end.Value * Scale) : Rows));
        if (last > first) dirty.AsSpan(first, last - first).Fill(true);
    }

    public void Line(ref MessagePackReader r, bool[] dirty)
    {
        int row = r.ReadInt32(), col = r.ReadInt32(), style = 0;
        Damage(dirty, row, row + 1);
        var line = this[row];
        for (int count = r.ReadArrayHeader(); count > 0; count--)
        {
            int n = r.ReadArrayHeader();
            var text = r.ReadString();
            if (n >= 2) style = r.ReadInt32();
            int repeat = n >= 3 ? r.ReadInt32() : 1;
            line.Slice(col, repeat).Fill(new(text, style));
            col += repeat;
            for (int i = 3; i < n; i++) r.Skip();
        }
    }

    public void Scroll(int top, int bottom, int left, int right, int rows)
    {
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
