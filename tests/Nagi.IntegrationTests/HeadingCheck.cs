using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class HeadingCheck(bool enlargedH5)
{
    [DllImport("TextureProbe")] static extern int headingWidth(nint texture, int row);
    [DllImport("TextureProbe")] static extern int checkLivePadding(int padded);
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int row);

    enum Step { Start, Body, Down, Next, Up, End, First, Preview, Marked, Unmarked, Shrink, Reset, Marker, Latin, Wide, Restore, Disabled }
    (ulong Top, ulong Bottom) original, latin;
    static (ulong Top, ulong Bottom) Pixels() => (headingRowHash(currentTexture(), 1), headingRowHash(currentTexture(), 2));
    Step step;
    int titleWidth;
    public string Status => step.ToString();

    void CheckLayout(Grid grid)
    {
        if (grid[1][2].Text != "H" || grid[12][2].Text != "#" || headingWidth(currentTexture(), 1) != titleWidth)
            throw new IOException("Moving the cursor changed heading size or line positions");
    }

    public bool Advance(Grid grid, Rpc rpc)
    {
        switch (step)
        {
            case Step.Start:
                step = Step.Body;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_set_lines(0,0,-1,false,{'foo','# bar','baz'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.api.nvim_buf_set_extmark(0,vim.api.nvim_create_namespace('annotation'),1,0,{virt_text={{'note'}},virt_text_pos='eol',priority=300}); nagi.g.markdown_auto=true; vim.bo.filetype='markdown'
                    """);
                break;
            case Step.Body when grid[0][0].Text == "f" && grid[3][0].Text == "b":
                if (!Enumerable.Range(8, 4).Any(x => grid[1][x].Text == "n") ||
                    grid.Colors(grid[1][7].Style, false).flags != grid.Colors(grid[1][2].Style, false).flags)
                    throw new IOException("EOL annotation overlaps the enlarged heading");
                step = Step.Down;
                rpc.Send("nvim_command", "lua nagi.g.markdown_auto = nil; vim.cmd('normal! j')");
                break;
            case Step.Down when grid.Y == 1 && grid.X == 2 && grid[1][2].Text == "b":
                step = Step.Next;
                rpc.Send("nvim_input", "<Down>");
                break;
            case Step.Next when grid.Y == 3 && grid.X == 0:
                step = Step.Up;
                rpc.Send("nvim_input", "<Up>");
                break;
            case Step.Up when grid.Y == 1 && grid.X == 2:
                step = Step.End;
                rpc.Send("nvim_input", "$");
                break;
            case Step.End when grid.Y == 1 && grid.X == 4:
                step = Step.First;
                rpc.Send("nvim_input", "^");
                break;
            case Step.First when grid.Y == 1 && grid.X == 2:
                step = Step.Preview;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_clear_namespace(0,vim.api.nvim_create_namespace('annotation'),0,-1); vim.cmd('NagiMarkdown'); vim.api.nvim_set_hl(0,'@markup.heading.1.markdown',{fg=0xc496fa,italic=true}); vim.api.nvim_win_set_cursor(0,{1,0}); local lines = {'body'}; for n=1,5 do table.insert(lines, string.rep('#',n)..' Heading 見出し') end; vim.list_extend(lines,{'~~~','# fenced','~~~'}); vim.api.nvim_buf_set_lines(0,0,-1,false,lines); vim.bo.filetype='markdown'; vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Preview when grid[1][2].Text == "H" && grid[12][2].Text == "#":
                var heading = grid.Colors(grid[1][2].Style, false);
                if (heading.fg != 0xc496fa || (heading.flags & 3) != 2)
                    throw new IOException("Heading did not respect the editor highlight");
                titleWidth = headingWidth(currentTexture(), 1);
                int previous = int.MaxValue;
                for (int level = 1; level <= 5; level++)
                {
                    int width = headingWidth(currentTexture(), 2*level-1);
                    if (width <= 0 || (level == 5 && enlargedH5 ? width <= titleWidth : width >= previous))
                        throw new IOException($"H{level} width {width} after {previous}");
                    previous = width;
                }
                original = Pixels();
                step = Step.Marked;
                rpc.Send("nvim_command", "lua nagi.mark.add('見出し',{color='#ffa858'})");
                break;
            case Step.Marked when grid.HeadingOverlay(grid[1][10].Style, 1).mark >= 0:
                if (grid.HeadingOverlay(grid[1][10].Style, 1).mark != 0xffa858)
                    throw new IOException("The enlarged heading lost its word color");
                var marked = Pixels();
                if (marked.Top == original.Top || marked.Bottom == original.Bottom)
                    throw new IOException("A word box did not cover both halves of the enlarged heading");
                step = Step.Unmarked;
                rpc.Send("nvim_command", "NagiMarkClear");
                break;
            case Step.Unmarked when grid.HeadingOverlay(grid[1][10].Style, 1).mark < 0:
                if (Pixels() != original) throw new IOException("Clearing a heading box left stale pixels");
                step = Step.Shrink;
                rpc.Send("nvim_command", """
                    lua local g = nagi.g
                    g.window_padding = g.window_padding.left == 0 and { top=3, bottom=7, right=9, left=5 }
                      or { top=0, bottom=0, right=0, left=0 }
                    g.web_persistent = not g.web_persistent
                    g.markdown_heading_scale = { h1 = 0.8 }
                    """.Replace('\n', ' '));
                break;
            case Step.Shrink when headingWidth(currentTexture(), 1) < titleWidth:
                if (checkLivePadding(enlargedH5 ? 0 : 1) == 0 || grid.Views.PersistentWeb != enlargedH5)
                    throw new IOException("Live padding or web settings did not reach the GUI");
                step = Step.Reset;
                rpc.Send("nvim_command", "lua nagi.g.window_padding = nil; nagi.g.web_persistent = nil; nagi.g.markdown_heading_scale = nil");
                break;
            case Step.Reset when Pixels() == original:
                if (checkLivePadding(enlargedH5 ? 1 : 0) == 0 || grid.Views.PersistentWeb == enlargedH5)
                    throw new IOException("Startup settings were not restored");
                step = Step.Marker;
                rpc.Send("nvim_input", "j");
                break;
            case Step.Marker when grid.Y == 1 && grid.X == 2:
                CheckLayout(grid);
                step = Step.Latin;
                rpc.Send("nvim_input", "2l");
                break;
            case Step.Latin when grid.Y == 1 && grid.X == 4:
                CheckLayout(grid);
                latin = Pixels();
                if (latin.Top == original.Top || latin.Bottom == original.Bottom)
                    throw new IOException("Heading cursor missing from a row");
                step = Step.Wide;
                rpc.Send("nvim_input", "6l");
                break;
            case Step.Wide when grid.Y == 1 && grid.X == 10:
                CheckLayout(grid);
                var wide = Pixels();
                if (wide.Top == latin.Top || wide.Bottom == latin.Bottom || wide == original)
                    throw new IOException("Heading cursor did not follow wide text");
                step = Step.Restore;
                rpc.Send("nvim_input", "k");
                break;
            case Step.Restore when grid.Y == 0 && grid[1][2].Text == "H":
                CheckLayout(grid);
                if (Pixels() != original) throw new IOException("Heading cursor left stale pixels");
                step = Step.Disabled;
                rpc.Send("nvim_command", "NagiMarkdown");
                break;
            case Step.Disabled when grid[1][0].Text == "#" && grid[5][4].Text == "#":
                return true;
        }
        return false;
    }
}
