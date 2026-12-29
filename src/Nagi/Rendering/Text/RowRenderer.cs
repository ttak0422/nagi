using System.Runtime.InteropServices;
using System.Text;
using Nagi.Neovim;
using Nagi.Kitty;

namespace Nagi.Rendering.Text;

// Owned by the RPC reader. Reuse both buffers across rows and frames.
sealed class RowRenderer
{
    [StructLayout(LayoutKind.Sequential)]
    struct DrawCell
    {
        public int Width, Foreground, Background, Flags, Length, IconColumns, Fill;
        public int SelectionStart, SelectionEnd;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct DrawCursor
    {
        public int Index, Foreground, Background, Shape, Percentage, Start, End;
    }

    // Ordinary spans use grid columns. A shaped title uses UTF-16 offsets
    // relative to its DrawCell, just like its selection and cursor.
    [StructLayout(LayoutKind.Sequential)]
    struct WordBox
    {
        public int Start, End, Color, Heading;
    }

    [DllImport("MacView")]
    static extern unsafe int drawRow(double now, int y, DrawCell* cells, int count, char* text, byte* typography,
        DrawCursor* cursor, WordBox* boxes, int boxCount, int columns);

    WordBox[] boxes = [];
    DrawCell[] cells = [];
    char[] text = [];
    byte[] typography = [];

    void AddBox(ref int count, int start, int end, int color, int heading = -1)
    {
        if (count > 0 && boxes[count-1].End == start && boxes[count-1].Color == color && boxes[count-1].Heading == heading)
            boxes[count-1].End = end;
        else
        {
            if (boxes.Length == count) Array.Resize(ref boxes, Math.Max(4, count*2));
            boxes[count++] = new() { Start = start, End = end, Color = color, Heading = heading };
        }
    }

    // -2 clears old ink for the wallpaper, distinct from a shadow's -1
    // which leaves the underlying window untouched. See CoreText.m.
    internal static int DefaultBackground(Grid grid, WindowGrid? layer) =>
        grid.Wallpaper.Visible && layer?.Floating != true ? -2 : grid.Background;

    // A private-use icon can borrow a following space without moving the grid.
    // Separators and graph connections must end at the original cell edges.
    internal static int IconColumns(ReadOnlySpan<char> glyph, bool canBorrowSpace)
    {
        if (Rune.DecodeFromUtf16(glyph, out var rune, out _) != System.Buffers.OperationStatus.Done)
            return 0;
        return rune.Value switch
        {
            >= 0xE0A0 and <= 0xE0D7 => 0,
            >= 0xF5D0 and <= 0xF60D when glyph.Length == 1 => 0,
            >= 0xE000 and <= 0xF8FF or >= 0xF0000 and <= 0xFFFFD or >= 0x100000 and <= 0x10FFFD
                => canBorrowSpace ? 2 : 1,
            _ => 0
        };
    }

    public unsafe int Draw(double now, Grid grid, int y, int cursorX, int cursorY, WindowGrid? layer = null,
        bool scrolling = false)
    {
        ReadOnlySpan<Cell> line = scrolling ? layer!.Viewport.Row(y) : layer == null ? grid[y] : layer[y];
        if (cells.Length < line.Length) cells = new DrawCell[line.Length];
        if (text.Length < line.Length) text = new char[line.Length];
        int count = 0, used = 0, boxCount = 0;
        DrawCursor cursor = new() { Index = -1 };
        int selected = grid.Cursor.Visible && y == cursorY ? cursorX : -1;
        int background = DefaultBackground(grid, layer);
        var frame = scrolling ? default : layer?.Frame ?? default;
        bool shadow = frame.Kind == FrameKind.Shadow;
        bool edge = y == layer?.Height - 1 || (!shadow && y == 0);
        for (int x = 0; x < line.Length;)
        {
            var cell = line[x];
            ref var dst = ref cells[count++];
            // The native raster cache compares all fields of the resolved cell.
            dst = default;
            dst.Width = x+1 < line.Length && line[x+1].Text == "" ? 2 : 1;
            (dst.Foreground,dst.Background,dst.Flags) = grid.Colors(cell.Style, false, background, out int mark);
            // The native frame replaces only its own glyphs. Keep cell backgrounds,
            // titles, footers and any box drawing inside the buffer unchanged.
            if (frame.Kind != FrameKind.Cells && (edge || x == line.Length - 1 || (!shadow && x == 0)) &&
                (cell.Style == frame.Style || cell.Style == frame.Through))
            {
                if (shadow) dst.Background = -1; // Keep the shadow over the grid below.
                dst.Width = 1;
                dst.Flags = 0;
                x++;
                continue;
            }
            int decoration = dst.Flags >> 8;
            // Rounded fills leave the Normal background visible at the corners.
            if (decoration == 81 || decoration >= 128)
            {
                dst.Fill = dst.Background < 0 ? grid.Background : dst.Background;
                dst.Background = background;
                if (decoration == 81) decoration = 0; // Keep one cell per inline code glyph.
            }
            // Combine across syntax colors and the cursor. Keep the outline
            // outside the 32-column glyph cache so it crosses strips intact.
            if (mark >= 0 && decoration == 0) AddBox(ref boxCount, x, x + dst.Width, mark);
            int target = decoration is >= 9 and <= 14 && y == cursorY + 1 && grid.Cursor.Visible ? cursorX : selected;
            if (decoration != 0)
            {
                int start = x, offset = used;
                // Each clip uses the selection on the source row, in shaped text offsets.
                ReadOnlySpan<Cell> source = line;
                if (decoration is >= 9 and <= 14 && (scrolling || y > 0))
                    source = scrolling ? layer!.Viewport.Row(y - 1) : layer == null ? grid[y - 1] : layer[y - 1];
                // Hidden markup occupies source columns but has no ink.
                while (x < line.Length && line[x].Text == " " &&
                    (line[x].Style == cell.Style || (decoration < 16 && grid.Colors(line[x].Style, false).flags >> 8 == decoration))) x++;
                if (target >= start && target < x) cursor.Start = cursor.End = 0;
                // Shape the whole title at one scale even when inline faces change.
                while (x < line.Length)
                {
                    int flags = line[x].Style == cell.Style ? dst.Flags : grid.Colors(line[x].Style, false).flags;
                    if ((flags >> 8) != decoration) break;
                    var part = line[x].Text.AsSpan();
                    int end = checked(used + part.Length);
                    if (end > text.Length) Array.Resize(ref text, Math.Max(end, text.Length*2));
                    if (decoration < 16)
                    {
                        if (end > typography.Length) Array.Resize(ref typography, text.Length);
                        typography.AsSpan(used, part.Length).Fill((byte)(flags & 15));
                        var (selection, outline) = grid.HeadingOverlay(source[x].Style, decoration & 7);
                        if (outline >= 0 && !part.IsEmpty)
                            AddBox(ref boxCount, used - offset, end - offset, outline, count - 1);
                        if (selection >= 0)
                        {
                            if (dst.SelectionEnd == 0)
                            {
                                dst.SelectionStart = used - offset;
                                dst.Fill = selection;
                            }
                            dst.SelectionEnd = end - offset;
                        }
                    }
                    if (x == target)
                    {
                        cursor.Start = used - offset;
                        cursor.End = end - offset;
                    }
                    part.CopyTo(text.AsSpan(used));
                    used = end;
                    x++;
                }
                dst.Width = x - start;
                dst.Length = text.AsSpan(offset, used - offset).TrimEnd(' ').Length;
                used = offset + dst.Length;
                if (target < start || target >= x) continue;
            }
            if (decoration != 0 || x == selected)
            {
                var style = grid.Cursor.Style;
                cursor.Index = count - 1;
                cursor.Shape = (int)style.Shape;
                cursor.Percentage = style.Percentage;
                (cursor.Foreground, cursor.Background, _) = grid.Colors(cell.Style, true);
            }
            if (decoration != 0) continue;
            var glyph = cell.Text.AsSpan();
            dst.IconColumns = dst.Width == 1 && !glyph.IsEmpty && glyph[0] >= '\uDB80'
                ? IconColumns(glyph, x+1 < line.Length && line[x+1].Text == " " &&
                    (y != cursorY || (cursorX != x && cursorX != x+1)))
                : 0;
            if (glyph.IsEmpty || (glyph.Length == 1 && glyph[0] == ' ') ||
                (glyph.Length >= 2 && KittyGraphics.Placeholder(cell.Text)))
            {
                dst.Length = 0;
            }
            else
            {
                int end = checked(used + glyph.Length);
                if (end > text.Length) Array.Resize(ref text, Math.Max(end, text.Length*2));
                glyph.CopyTo(text.AsSpan(used));
                dst.Length = glyph.Length;
                used = end;
            }
            x += dst.Width;
        }
        fixed (DrawCell* row = cells)
        fixed (char* chars = text)
        fixed (byte* styles = typography)
        fixed (WordBox* data = boxes)
            return drawRow(now, y, row, count, chars, styles, &cursor, data, boxCount, line.Length);
    }
}
