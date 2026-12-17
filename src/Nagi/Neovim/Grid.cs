using MessagePack;
using Nagi.Kitty;

namespace Nagi.Neovim;

readonly record struct Cell(string? Text, int Style);
readonly record struct Style(int Foreground, int Background, bool Reverse, bool Bold, bool Italic, bool Underline);

sealed class Grid(Action<Grid> present)
{
    public readonly KittyGraphics Graphics = new();
    public int Width { get; private set; }
    public int Height { get; private set; }
    public int X, Y;
    public readonly Cursor Cursor = new();

    void RestartCursor()
    {
        Cursor.Restart(Environment.TickCount64);
        if ((uint)Y < Height) Dirty[Y] = true;
    }
    public Cell[] Cells = [];
    public Span<Cell> this[int row] => Cells.AsSpan(row * Width, Width);
    public bool[] Dirty = [];
    public string GuiFont { get; private set; } = "";
    public double? FontSizeOverride { get; private set; }

    public void SetFontSize(double? points)
    {
        if (points is double size && !(size is >= 1 and <= 128)) return;
        if (points == FontSizeOverride) return;
        FontSizeOverride = points;
        Array.Fill(Dirty, true);
        if (!updating) Flush();
    }

    public int Background = 0x181818;
    int foreground = 0xeeeeee;
    readonly Dictionary<int, Style> styles = new();

    public (int fg, int bg, int flags) Colors(int id, bool cursor)
    {
        if (!styles.TryGetValue(id, out var s)) s = new(-1, -1, false, false, false, false);
        int fg = s.Foreground < 0 ? foreground : s.Foreground;
        int bg = s.Background < 0 ? Background : s.Background;
        if (s.Reverse) (fg, bg) = (bg, fg);
        if (cursor)
        {
            int attr = Cursor.Style.Attribute;
            if (attr == 0 || !styles.TryGetValue(attr, out var highlight))
                (fg, bg) = (bg, fg);
            else
            {
                int cursorFg = highlight.Foreground < 0 ? foreground : highlight.Foreground;
                int cursorBg = highlight.Background < 0 ? Background : highlight.Background;
                if (highlight.Reverse) (cursorFg, cursorBg) = (cursorBg, cursorFg);
                (fg, bg) = (cursorFg, cursorBg);
            }
        }
        return (fg, bg, (s.Bold ? 1 : 0) | (s.Italic ? 2 : 0) | (s.Underline ? 4 : 0));
    }

    bool updating;
    public int Tick()
    {
        if (updating) return Timeout.Infinite;
        int delay = Graphics.Tick(this);
        if ((uint)Y < Height && (uint)X < Width)
        {
            bool visible = Cursor.Visible;
            int blink = Cursor.Tick(Environment.TickCount64);
            if (visible != Cursor.Visible) Dirty[Y] = true;
            if (blink != Timeout.Infinite && (delay == Timeout.Infinite || blink < delay)) delay = blink;
        }
        Flush();
        return delay;
    }

    void Flush()
    {
        if (Width == 0 || !Dirty.Contains(true)) return;
        present(this);
        Array.Clear(Dirty);
    }

    public void Redraw(ref MessagePackReader r)
    {
        for (int groups = r.ReadArrayHeader(); groups > 0; groups--)
        {
            int calls = r.ReadArrayHeader() - 1;
            var name = r.ReadString();
            for (; calls > 0; calls--)
            {
                int n = r.ReadArrayHeader();
                updating = true;
                switch (name)
                {
                    case "option_set":
                        if (r.ReadString() == "guifont")
                        {
                            var font = r.ReadString() ?? "";
                            if (font != GuiFont)
                            {
                                GuiFont = font;
                                Array.Fill(Dirty, true);
                            }
                            n--;
                        }
                        n--;
                        break;
                    case "ui_send":
                        Graphics.Receive(r.ReadString() ?? "", this);
                        n--;
                        break;
                    case "grid_resize":
                        r.Skip();
                        Width = r.ReadInt32(); Height = r.ReadInt32();
                        Cells = new Cell[checked(Width * Height)];
                        Dirty = new bool[Height];
                        Array.Fill(Dirty, true);
                        n -= 3;
                        break;
                    case "default_colors_set":
                        int fg = r.ReadInt32(), bg = r.ReadInt32();
                        if (fg >= 0) foreground = fg;
                        if (bg >= 0) Background = bg;
                        Array.Fill(Dirty, true);
                        n -= 2;
                        break;
                    case "hl_attr_define":
                        int id = r.ReadInt32();
                        styles[id] = ReadStyle(ref r);
                        if (id == Cursor.Style.Attribute && (uint)Y < Height) Dirty[Y] = true;
                        n -= 2;
                        break;
                    case "grid_clear":
                        Array.Clear(Cells); Array.Fill(Dirty, true);
                        break;
                    case "grid_line":
                        r.Skip();
                        Line(ref r);
                        n -= 4;
                        break;
                    case "grid_scroll":
                        r.Skip();
                        Scroll(r.ReadInt32(), r.ReadInt32(), r.ReadInt32(), r.ReadInt32(), r.ReadInt32());
                        n -= 6;
                        break;
                    case "mode_info_set":
                        Cursor.ReadModes(ref r);
                        RestartCursor();
                        n -= 2;
                        break;
                    case "mode_change":
                        r.Skip();
                        Cursor.Select(r.ReadInt32());
                        RestartCursor();
                        n -= 2;
                        break;
                    case "busy_start":
                    case "busy_stop":
                        Cursor.Busy = name == "busy_start";
                        RestartCursor();
                        break;
                    case "grid_cursor_goto":
                        r.Skip();
                        if ((uint)Y < Height) Dirty[Y] = true;
                        Y = r.ReadInt32(); X = r.ReadInt32();
                        RestartCursor();
                        n -= 3;
                        break;
                    case "flush":
                        updating = false;
                        Flush();
                        break;
                }
                while (n-- > 0) r.Skip();
            }
        }
    }

    static Style ReadStyle(ref MessagePackReader r)
    {
        int fg = -1, bg = -1;
        bool reverse = false, bold = false, italic = false, underline = false;
        for (int i = r.ReadMapHeader(); i > 0; i--)
        {
            switch (r.ReadString())
            {
                case "foreground": fg = r.ReadInt32(); break;
                case "background": bg = r.ReadInt32(); break;
                case "reverse": reverse = r.ReadBoolean(); break;
                case "bold": bold = r.ReadBoolean(); break;
                case "italic": italic = r.ReadBoolean(); break;
                case "underline": case "undercurl": underline = r.ReadBoolean(); break;
                default: r.Skip(); break;
            }
        }
        return new(fg, bg, reverse, bold, italic, underline);
    }

    void Line(ref MessagePackReader r)
    {
        int row = r.ReadInt32(), col = r.ReadInt32(), style = 0;
        Dirty[row] = true;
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

    // ext_linegrid currently only scrolls vertically. Copy in overlap-safe order.
    public void Scroll(int top, int bottom, int left, int right, int rows)
    {
        for (int i = 0; i < bottom - top; i++)
        {
            int y = rows > 0 ? top + i : bottom - 1 - i;
            int from = y + rows;
            var dst = this[y][left..right];
            if (from >= top && from < bottom) this[from][left..right].CopyTo(dst);
            else dst.Clear();
            Dirty[y] = true;
        }
    }
}
