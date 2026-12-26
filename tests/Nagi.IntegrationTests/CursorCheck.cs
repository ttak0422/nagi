using System.Runtime.InteropServices;
using Nagi.Configuration;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class CursorCheck
{
    [DllImport("MacView")] static extern nint capturePresentation(int enabled);
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern int cursorInkMatches(nint image, nint bitmap, int x, int y, int width, int rgb);
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int y);

    const int Color = 0x28c196;
    enum Step
    {
        Start, Ready, Horizontal, Diagonal, Reverse, Disable, CrossStrip, Back, SideBySide, Right, Stacked, Down,
        Single, EnterFloat, FloatReady, InsideFloat, FloatMoved, LeaveFloat, Returned, ReenterFloat, CloseFloat, Closed
    }
    Step step;
    CursorSettings startup;
    nint image;
    ulong originalRow;
    int floatWindow;
    bool extended, shortened, diagonal;
    public string Status => step.ToString();

    void CheckClear()
    {
        for (int y = 2; y <= 8; y++)
            if (headingRowHash(image, y) != headingRowHash(currentTexture(), y))
                throw new IOException($"Cursor left pixels on row {y} after {step}");
    }

    public bool Advance(Grid grid, Rpc rpc)
    {
        void Lua(string code) => rpc.Send("nvim_command", "lua " + code);
        bool Filled(int x, int y) => cellPixel(image, x, y) == Color;
        void CheckInk(int width)
        {
            if (cursorInkMatches(image, currentTexture(), grid.X, grid.Y, width, Color) == 0)
                throw new IOException($"Missing or obscured cursor glyph during {step}");
        }
        void CheckTrail(int x, int y)
        {
            CheckInk(1);
            if (!grid.Motion.Active || !Filled(x, y) || cellPixel(currentTexture(), x, y) == Color)
                throw new IOException($"Missing cursor trail at ({x}, {y}) during {step}");
        }
        switch (step)
        {
            case Step.Start:
                startup = grid.CursorSettings;
                step = Step.Ready;
                Lua("""
                    nagi.g.cursor_smear = true
                    nagi.g.cursor_duration = 0.3
                    nagi.g.cursor_easing = 'linear'
                    vim.cmd('tabnew | set showtabline=0 | setlocal bufhidden=wipe nowrap | highlight TestCaret guibg=#28c196 guifg=#000000')
                    vim.o.guicursor = 'n:block-TestCaret'
                    local line = '   a           X' .. string.rep('a',15) .. '日Z' .. string.rep('b',12)
                    vim.api.nvim_buf_set_lines(0,0,-1,false,{'','',line,'','','','','','   日'})
                    vim.api.nvim_win_set_cursor(0,{3,3})
                    """.Replace('\n', ' '));
                break;
            case Step.Ready when grid.X == 3 && grid.Y == 2 && grid[2][15].Text == "X" && !grid.Motion.Active:
                if (grid.CursorSettings is not { Smear: true, Duration: 0.3, Easing.Name: "linear" })
                    throw new IOException($"Wrong live cursor settings: {grid.CursorSettings}");
                image = capturePresentation(1);
                if (image == 0) throw new IOException("Could not read back the Metal drawable");
                step = Step.Horizontal;
                Lua("vim.api.nvim_win_set_cursor(0,{3,15})");
                break;
            case Step.Horizontal when grid.X == 15:
                CheckInk(1);
                if (cellPixel(currentTexture(), 9, 2) == Color)
                    throw new IOException("Cursor motion changed the persistent bitmap");
                if (grid.Motion.Active)
                {
                    extended |= Filled(9, 2) && Filled(13, 2);
                    shortened |= extended && !Filled(9, 2) && Filled(13, 2);
                    break;
                }
                if (!shortened) throw new IOException("Cursor did not stretch and contract");
                CheckClear();
                step = Step.Diagonal;
                Lua("vim.api.nvim_win_set_cursor(0,{9,3})");
                break;
            case Step.Diagonal when grid.Y == 8:
                CheckInk(2);
                diagonal |= Filled(9, 5) && !Filled(9, 3) && !Filled(9, 7);
                if (grid.Motion.Tail.Y < 5) break;
                if (!diagonal || !grid.Motion.Active) throw new IOException("Missing diagonal cursor smear");
                step = Step.Reverse;
                Lua("vim.api.nvim_win_set_cursor(0,{3,15})");
                break;
            case Step.Reverse when grid.X == 15:
                CheckInk(1);
                if (!grid.Motion.Active || Filled(4, 8) || !Filled(13, 3))
                    throw new IOException("Cursor did not reverse from the moving tail");
                step = Step.Disable;
                Lua("nagi.g.cursor_smear = false");
                break;
            case Step.Disable when !grid.CursorSettings.Smear:
                if (grid.Motion.Active) throw new IOException("Disabled cursor still animating");
                CheckClear();
                // The wide character straddles the 32-column raster cache boundary.
                originalRow = headingRowHash(currentTexture(), 2);
                step = Step.CrossStrip;
                Lua("vim.api.nvim_win_set_cursor(0,{3,34})");
                break;
            case Step.CrossStrip when grid.X == 33:
                CheckInk(1);
                step = Step.Back;
                Lua("vim.api.nvim_win_set_cursor(0,{3,15})");
                break;
            case Step.Back when grid.X == 15:
                if (headingRowHash(currentTexture(), 2) != originalRow)
                    throw new IOException("Cursor changed the cached text after crossing a strip boundary");
                // Enter each split only after both views have settled on the same buffer cell.
                step = Step.SideBySide;
                Lua("nagi.g.cursor_smear = true; vim.cmd('leftabove vsplit')");
                break;
            case Step.SideBySide when grid.Layers.Count(w => !w.Floating) == 2 && !grid.Motion.Active:
                step = Step.Right;
                rpc.Send("nvim_input", "<C-w>l");
                break;
            case Step.Right when grid.X > 15:
                CheckTrail(grid.X - grid.LocalX - 1, grid.Y);
                step = Step.Stacked;
                Lua("vim.cmd('wincmd K')");
                break;
            case Step.Stacked when grid.X == 15 && grid.Y == 2 && !grid.Motion.Active:
                step = Step.Down;
                rpc.Send("nvim_input", "<C-w>j");
                break;
            case Step.Down when grid.Y > 2:
                CheckTrail(grid.X, grid.Y - grid.LocalY - 1);
                step = Step.Single;
                Lua("vim.cmd('only')");
                break;
            case Step.Single when grid.X == 15 && grid.Y == 2 && !grid.Motion.Active:
                // Align the float's first content row with the cursor, including the border.
                step = Step.EnterFloat;
                Lua("""
                    local a = vim.api
                    local buf = a.nvim_create_buf(false, true)
                    vim.bo[buf].bufhidden = 'wipe'
                    a.nvim_buf_set_lines(buf,0,-1,false,{'A           B'})
                    a.nvim_open_win(buf,true,{relative='editor',row=1,col=23,width=16,height=3,border='rounded',style='minimal'})
                    """.Replace('\n', ' '));
                break;
            case Step.EnterFloat when grid.X == 24 && grid.Y == 2:
                CheckTrail(20, 2);
                step = Step.FloatReady;
                break;
            case Step.FloatReady when !grid.Motion.Active:
                CheckClear();
                step = Step.InsideFloat;
                Lua("vim.api.nvim_win_set_cursor(0,{1,12})");
                break;
            case Step.InsideFloat when grid.X == 36 && grid.Y == 2:
                CheckTrail(30, 2);
                step = Step.FloatMoved;
                break;
            case Step.FloatMoved when !grid.Motion.Active:
                floatWindow = grid.Layers.Single(w => w.Id == grid.CursorGrid).Window;
                step = Step.LeaveFloat;
                Lua($"vim.api.nvim_set_current_win({grid.Layers.Single(w => !w.Floating).Window})");
                break;
            case Step.LeaveFloat when grid.X == 15 && grid.Y == 2:
                CheckTrail(23, 2);
                step = Step.Returned;
                break;
            case Step.Returned when !grid.Motion.Active:
                CheckClear();
                step = Step.ReenterFloat;
                Lua($"vim.api.nvim_set_current_win({floatWindow})");
                break;
            case Step.ReenterFloat when grid.X == 36 && grid.Y == 2 && !grid.Motion.Active:
                step = Step.CloseFloat;
                Lua("vim.api.nvim_win_close(0,true)");
                break;
            case Step.CloseFloat when grid.X == 15 && grid.Y == 2:
                CheckTrail(23, 2);
                capturePresentation(0);
                step = Step.Closed;
                Lua("nagi.g.cursor_smear = nil; nagi.g.cursor_duration = nil; nagi.g.cursor_easing = nil; vim.cmd('tabclose! | set showtabline& guicursor&')");
                break;
            case Step.Closed when grid.X == 0 && grid.Y == 0:
                if (grid.CursorSettings != startup) throw new IOException("Cursor options did not reset");
                return true;
        }
        return false;
    }
}
