using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class InlineCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int row);

    enum Step { Start, Preview, Visual, Source, Move, Restore, Block, Edit, Back, Faces, Disabled }
    Step step;
    (ulong Top, ulong Bottom) heading;
    static (ulong Top, ulong Bottom) HeadingPixels() =>
        (headingRowHash(currentTexture(), 8), headingRowHash(currentTexture(), 9));
    public string Status => step.ToString();

    public bool Advance(Grid grid, Rpc rpc)
    {
        switch (step)
        {
            case Step.Start:
                step = Step.Preview;
                rpc.Send("nvim_command", """
                    lua
                        vim.o.background='dark';
                        vim.api.nvim_set_hl(0,'@markup.strong.markdown_inline',{fg=0xfdb457});
                        vim.api.nvim_set_hl(0,'@markup.italic.markdown_inline',{fg=0x8499ce});
                        vim.api.nvim_set_hl(0,'@markup.strikethrough.markdown_inline',{fg=0x878787});
                        vim.api.nvim_set_hl(0,'@markup.raw.markdown_inline',{bg=0x374458});
                        vim.api.nvim_set_hl(0,'@markup.link.label.markdown_inline',{fg=0x61dbef,underline=true});
                        vim.wo.conceallevel=0;
                        vim.wo.concealcursor='';
                        vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','**a** `あ` ~~b~~ *c* [link](https://example.com)!','~~~text','**raw**','~~~','','***両方*** __太字__ _斜体_ `**code**`','','## x **bold** *y* ***z***','','a **b** *c*','---','tail'});
                        vim.api.nvim_win_set_cursor(0,{1,0});
                        vim.cmd('NagiMarkdown')
                    """.Replace('\n', ' '));
                break;
            case Step.Preview when grid[1][0].Text == "a":
                int Flags(int x) => grid.Colors(grid[1][x].Style, false).flags;
                if ((Flags(0) & 1) == 0 || grid[1][3].Text != "あ" || grid[1][4].Text != "" ||
                    grid.Colors(grid[1][3].Style, false).bg != 0x374458 ||
                    (Flags(7) & 8) == 0 || (Flags(9) & 2) == 0 || (Flags(11) & 4) == 0 ||
                    grid.Colors(grid[1][11].Style, false).fg != 0x61dbef || grid[1][11].Text != "l" || grid[1][15].Text != "!" || grid[3][2].Text != "*")
                    throw new IOException("Incorrect inline styles, concealment or fenced text");
                int StyleAt(int x) => grid.Colors(grid[6][x].Style, false).flags & 3;
                if (grid.Colors(grid[1][0].Style, false).fg != 0xfdb457 ||
                    grid.Colors(grid[1][9].Style, false).fg != 0x8499ce ||
                    grid[6][0].Text != "両" || StyleAt(0) != 3 || StyleAt(5) != 1 || StyleAt(10) != 2 ||
                    grid[6][16].Text != "*" || StyleAt(16) != 0 || (grid.Colors(grid[3][4].Style, false).flags & 3) != 0)
                    throw new IOException("Markdown typography lost theme colors or leaked into code");
                foreach (int row in new[] { 8, 9, 11, 12 })
                {
                    int Face(int x) => grid.Colors(grid[row][x].Style, false).flags;
                    int start = row < 10 ? 5 : 2;
                    int italic = row < 10 ? 10 : 4;
                    if (grid[row][start].Text != "b" || (Face(start) & 1) == 0 ||
                        (Face(italic) & 2) == 0 || (Face(start) >> 8) != (row is 8 or 11 ? 2 : 10))
                        throw new IOException($"Heading markup failed at row {row}, {grid[row][start].Text}, {Face(start)}, {Face(italic)}");
                }
                // Simulate a plugin marking whitespace and EOL on selected lines.
                heading = HeadingPixels();
                step = Step.Visual;
                rpc.Send("nvim_command", """
                    lua
                        local ns=vim.api.nvim_create_namespace('selection-marks');
                        local function mark(row,col,s)
                            vim.api.nvim_buf_set_extmark(0,ns,row,col,{virt_text={{s,'Visual'}},virt_text_pos='overlay'})
                        end;
                        mark(8,2,'·'); mark(8,13,'·'); mark(11,3,'↲');
                        vim.cmd('normal! 2GV13G')
                    """.Replace('\n', ' '));
                break;
            case Step.Visual when grid.Y == 13:
                int Decoration(int row, int col) => grid.Colors(grid[row][col].Style, false).flags >> 8;
                if (grid[1][0].Text != "a" || grid[1][15].Text != "!" ||
                    Decoration(8, 2) != 2 || Decoration(8, 13) != 2 || Decoration(12, 3) != 10)
                    throw new IOException("Visual selection exposed Markdown or split a heading overlay");
                var selected = HeadingPixels();
                if (selected.Top == heading.Top || selected.Bottom == heading.Bottom)
                    throw new IOException("Visual selection did not cover both halves of the heading");
                step = Step.Source;
                rpc.Send("nvim_command", "lua vim.api.nvim_buf_clear_namespace(0,vim.api.nvim_create_namespace('selection-marks'),0,-1)");
                rpc.Send("nvim_input", "<Esc>2G0v");
                break;
            case Step.Source when grid.Y == 1 && grid[1][0].Text == "*":
                if (!string.Concat(grid[1].ToArray().Select(c => c.Text)).StartsWith("**a** `あ` ~~b~~ *c* [link](https://example.com)!"))
                    throw new IOException("Visual cursor line mixed Markdown source and preview");
                step = Step.Move;
                rpc.Send("nvim_input", "j");
                break;
            case Step.Move when grid.Y == 2 && grid[2][0].Text == "~":
                if (grid[1][0].Text != "a" || grid[1][15].Text != "!")
                    throw new IOException("Previous Visual line did not return to preview");
                step = Step.Restore;
                rpc.Send("nvim_input", "<Esc>");
                break;
            case Step.Restore when grid.Y == 2 && grid[2][0].Text == "▄":
                step = Step.Block;
                rpc.Send("nvim_input", "9G<C-v>");
                break;
            case Step.Block when grid.Y == 8 && grid[8][0].Text == "#":
                step = Step.Edit;
                rpc.Send("nvim_input", "<Esc>2GI");
                break;
            case Step.Edit when grid.Y == 1 && grid[1][0].Text == "*":
                if (HeadingPixels() != heading) throw new IOException("Visual selection left stale heading pixels");
                step = Step.Back;
                rpc.Send("nvim_input", "<C-c>");
                break;
            case Step.Back when grid.Y == 1 && grid[1][0].Text == "a":
                step = Step.Faces;
                rpc.Send("nvim_command", """
                    lua vim.cmd('normal! gg'); for _,name in ipairs({'strong','italic'}) do vim.api.nvim_set_hl(0,'@markup.'..name..'.markdown_inline',{}) end; vim.cmd('doautocmd ColorScheme'); vim.api.nvim_buf_set_lines(0,0,-1,false,{'faces','漢','**漢**','*漢*','***漢***'})
                    """);
                break;
            case Step.Faces when grid[0][0].Text == "f" && grid[4][0].Text == "漢":
                var texture = currentTexture();
                if (Enumerable.Range(1, 4).Select(row => headingRowHash(texture, row)).Distinct().Count() != 4)
                    throw new IOException("Regular, bold, italic and combined CJK text did not produce distinct pixels");
                step = Step.Disabled;
                rpc.Send("nvim_command", """
                    lua vim.cmd('NagiMarkdown'); if vim.wo.conceallevel==0 and vim.wo.concealcursor=='' then vim.api.nvim_set_current_line('ok') end
                    """);
                break;
            case Step.Disabled when grid[0][0].Text == "o" && grid[2][0].Text == "*":
                return true;
        }
        return false;
    }
}
