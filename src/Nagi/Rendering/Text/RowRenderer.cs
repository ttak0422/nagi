using System.Runtime.InteropServices;
using Nagi.Neovim;
using Nagi.Kitty;

namespace Nagi.Rendering.Text;

// Owned by the RPC reader. Reuse both buffers across rows and frames.
sealed class RowRenderer
{
    [StructLayout(LayoutKind.Sequential)]
    struct DrawCell
    {
        public int Width, Foreground, Background, Flags, Length;
    }

    [DllImport("MacView")]
    static extern unsafe void drawRow(int y, DrawCell* cells, int count, char* text);

    DrawCell[] cells = [];
    char[] text = [];

    public unsafe void Draw(Grid grid, int y, ReadOnlySpan<Cell> line)
    {
        if (cells.Length < line.Length) cells = new DrawCell[line.Length];
        if (text.Length < line.Length) text = new char[line.Length];
        int count = 0, used = 0;
        for (int x = 0; x < line.Length;)
        {
            var cell = line[x];
            ref var dst = ref cells[count++];
            dst.Width = x+1 < line.Length && line[x+1].Text == "" ? 2 : 1;
            (dst.Foreground,dst.Background,dst.Flags) = grid.Colors(cell.Style, y == grid.Y && x == grid.X);
            var glyph = cell.Text.AsSpan();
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
            drawRow(y, row, count, chars);
    }
}
