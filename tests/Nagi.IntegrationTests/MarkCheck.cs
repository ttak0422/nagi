using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class MarkCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int edgePixel(nint texture, int x, int y, int dx, int dy);

    const int Amber = 0xffbb57, Blue = 0x72caff, Pink = 0xff749d;
    enum Step { Start, Marked, Recolored, Edited, Other, Dark, Light, Restored, Toggle, Clear }
    Step step;
    public string Status => step.ToString();

    // Probe the flat top of the native outline, away from the corners and glyphs.
    static int StrokeAt(int row, int col) => edgePixel(currentTexture(), col, row, 4, 1);

    public bool Advance(Grid grid, Rpc rpc)
    {
        switch (step)
        {
            case Step.Start:
                step = Step.Marked;
                rpc.Send("nvim_command", """
                    lua local api = vim.api
                    vim.g.mark_original = api.nvim_get_current_buf()
                    local buf = api.nvim_create_buf(false, true)
                    vim.g.mark_buf = buf
                    api.nvim_set_current_buf(buf)
                    api.nvim_buf_set_lines(buf,0,-1,false,{
                      'hello hello() Hello hello_world', '挨拶 hello', string.rep(' ',30)..'hello', 'A'})
                    local style = api.nvim_get_hl(0,{name='NagiMark'})
                    assert(style.sp == (vim.o.background == 'dark' and 0x65dfc6 or 0x007568))
                    nagi.mark.set_default_color('#ffbb57')
                    api.nvim_set_hl(0,'TestUnderline',{sp=0xff0000,undercurl=true,fg=0xabcdef})
                    api.nvim_buf_set_extmark(buf,api.nvim_create_namespace('test.underline'),2,31,
                      {end_col=34,hl_group='TestUnderline'})
                    local tick, search, hist = api.nvim_buf_get_changedtick(buf), vim.fn.getreg('/'), vim.fn.histnr('search')
                    api.nvim_win_set_cursor(0,{1,5})
                    vim.cmd('NagiMark')
                    api.nvim_win_set_cursor(0,{1,2})
                    vim.cmd('NagiMark')
                    nagi.mark.add('挨拶',{buf=buf,color=0x72caff})
                    nagi.mark.add('挨拶',buf)
                    nagi.mark.add('Hello')
                    nagi.mark.remove('Hello')
                    assert(not pcall(nagi.mark.add,'hello world'))
                    assert(vim.fn.getreg('/')==search and api.nvim_buf_get_changedtick(buf)==tick)
                    assert(vim.fn.histnr('search')==hist)
                    """);
                break;
            case Step.Marked when grid[3][0].Text == "A":
                if (StrokeAt(0, 1) != Amber || StrokeAt(0, 7) != Amber || StrokeAt(0, 15) == Amber || StrokeAt(0, 21) == Amber ||
                    StrokeAt(1, 2) != Blue || StrokeAt(1, 6) != Amber || StrokeAt(2, 32) != Amber ||
                    grid.Colors(grid[2][32].Style, false).fg != 0xabcdef)
                    throw new IOException("Incorrect word boundary, wide glyph or combined mark style");
                step = Step.Recolored;
                rpc.Send("nvim_command", """
                    lua local m = nagi.mark
                    m.add('hello',{color='#ff749d'})
                    m.add('hello')
                    assert(not pcall(m.add,'hello',{color='#wrong'}))
                    assert(not pcall(m.set_default_color,{dark=0xff0000}))
                    """);
                break;
            case Step.Recolored when StrokeAt(0, 1) == Pink:
                if (StrokeAt(0, 7) != Pink || StrokeAt(1, 2) != Blue || StrokeAt(1, 6) != Pink ||
                    StrokeAt(2, 32) != Pink || grid.Colors(grid[2][32].Style, false).fg != 0xabcdef)
                    throw new IOException("Recoloring a word changed another mark or lost the diagnostic style");
                step = Step.Edited;
                rpc.Send("nvim_command", "lua vim.api.nvim_buf_set_lines(0,1,2,false,{'hello changed'})");
                break;
            case Step.Edited when grid[1][0].Text == "h":
                if (StrokeAt(1, 2) != Pink || StrokeAt(1, 7) == Pink) throw new IOException("Word boxes did not follow the edit");
                step = Step.Other;
                rpc.Send("nvim_command", """
                    lua local api = vim.api
                    vim.g.mark_other = api.nvim_create_buf(false, true)
                    api.nvim_set_current_buf(vim.g.mark_other)
                    api.nvim_buf_set_lines(0,0,-1,false,{'hello','','','B'})
                    """);
                break;
            case Step.Other when grid[3][0].Text == "B":
                if (StrokeAt(0, 2) == Pink) throw new IOException("Word box leaked into a different buffer");
                step = Step.Dark;
                rpc.Send("nvim_command", """
                    lua vim.g.mark_background = vim.o.background
                    vim.o.background = 'dark'
                    nagi.mark.toggle({color={dark='red', light='#14706a'}})
                    """);
                break;
            case Step.Dark when StrokeAt(0, 2) == 0xff0000:
                step = Step.Light;
                rpc.Send("nvim_command", "set background=light");
                break;
            case Step.Light when StrokeAt(0, 2) == 0x14706a:
                step = Step.Restored;
                rpc.Send("nvim_command", """
                    lua vim.o.background = vim.g.mark_background
                    nagi.mark.add('hello',{buf=vim.g.mark_buf, color='default'})
                    vim.api.nvim_set_current_buf(vim.g.mark_buf)
                    """);
                break;
            case Step.Restored when grid[3][0].Text == "A":
                if (StrokeAt(0, 2) != Amber) throw new IOException("Missing default word color on return");
                step = Step.Toggle;
                rpc.Send("nvim_command", "NagiMark hello");
                break;
            case Step.Toggle when StrokeAt(0, 2) != Amber:
                if (StrokeAt(0, 7) == Amber || StrokeAt(2, 32) == Amber) throw new IOException("Toggle left stale marks");
                step = Step.Clear;
                rpc.Send("nvim_command", "lua nagi.mark.add('hello'); vim.cmd('NagiMarkClear'); vim.api.nvim_buf_set_lines(0,3,4,false,{'C'})");
                break;
            case Step.Clear when grid[3][0].Text == "C":
                if (StrokeAt(0, 2) == Amber) throw new IOException("Clear left stale marks");
                rpc.Send("nvim_command", """
                    lua local api = vim.api
                    nagi.mark.set_default_color(nil)
                    api.nvim_set_current_buf(vim.g.mark_original)
                    api.nvim_buf_delete(vim.g.mark_buf,{force=true})
                    api.nvim_buf_delete(vim.g.mark_other,{force=true})
                    """);
                return true;
        }
        return false;
    }
}
