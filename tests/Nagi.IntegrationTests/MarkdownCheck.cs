using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class MarkdownCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int row);

    [DllImport("TextureProbe")] static extern int previewSeam(nint texture);

    enum Step { Start, LongTable, Table, Rehighlight, ListEdit, ListBack, Multiline, Down, Last, Next, Up, Previous, Visual, Restore,
        Edit, Back, Top, Continuation, Below, Partial, Return, Break, Media, Enlarged, Reduced, Animation, Disabled }
    Step step;
    int gifColors, webpColors;
    public string Status => step.ToString();

    public bool Advance(Grid grid, Rpc rpc)
    {
        int Decoration(int row, int col = 0) => grid.Colors(grid[row][col].Style, false).flags >> 8;
        string Row(int row) => string.Concat(grid[row].ToArray().Select(c => c.Text)).TrimEnd();
        double ScrollOffset() => grid.Layers.Single(w => w.Id == grid.CursorGrid).ScrollOffset;
        void CheckStationaryTable()
        {
            if (ScrollOffset() != 0 || Row(0).Replace(" ", "") != "│日│<br>│" || Row(4) != "after")
                throw new IOException("Moving through a multiline cell scrolled the window");
        }
        switch (step)
        {
            case Step.Start:
                step = Step.LongTable;
                rpc.Send("nvim_command", """
                    lua
                        local rows = {'| H | K |', '| --- | ---: |'}
                        for i = 1, 300 do rows[#rows + 1] = '| x | z |' end
                        rows[121] = '| a\\|b | z |'
                        rows[122] = 'x | z'
                        rows[#rows] = '| 日本語の幅 | 12345 |'
                        vim.api.nvim_buf_set_lines(0, 0, -1, false, rows)
                        vim.api.nvim_win_set_cursor(0, {121, 0})
                        vim.cmd('normal! zt')
                        vim.cmd('NagiMarkdown')
                    """.ReplaceLineEndings(" "));
                break;
            case Step.LongTable when grid[0][0].Text == "│" && grid[0][2].Text == "a":
                // The widest row and the header are both outside the layout range.
                for (int y = 0; y < 3; y++)
                    if (grid[y][13].Text != "│" || grid[y][19].Text != "z" || grid[y][21].Text != "│")
                        throw new IOException($"Misaligned row {y} in a long table: {Row(y)}");
                if ((grid.Colors(grid[0][2].Style, false).flags & 1) != 0 || Row(0).Count(c => c == '│') != 3)
                    throw new IOException("A clipped table promoted a body row to a header or split an escaped pipe");
                step = Step.Table;
                rpc.Send("nvim_command", "NagiMarkdown");
                rpc.Send("nvim_command", """
                    lua
                        vim.bo.tabstop = 4
                        vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                            'body', '', '| abc | **d** |', '|:---:|----:|', '| *日* | aa |',
                            '| かきくけこ | [link](https://example.com) |', '', 'Title', '===', '', '###### Small', '',
                            '> [!TIP]', '> >\thint', '', '- [x] **ok**', '  - [ ]\ttodo', '    *  **太字**',
                            '  -\t**タブ**', '---', 'text[^1]', '', '[^1]: note',
                        })
                        vim.api.nvim_win_set_cursor(0, {1, 0})
                        vim.cmd('NagiMarkdown')
                    """.ReplaceLineEndings(" "));
                break;
            case Step.Table when grid[0][0].Text == "b" && grid[2][0].Text == "│":
                foreach (int row in new[] { 2, 4, 5 })
                    if (grid[row][13].Text != "│" || grid[row][20].Text != "│")
                        throw new IOException("Table columns do not align");
                if (grid[2][18].Text != "d" || grid[4][6].Text != "日" || grid[3][0].Text != "─" ||
                    Decoration(7) != 1 || Decoration(8) != 9 || Decoration(10) != 6 || Decoration(11) != 14 ||
                    grid[13][0].Text != "▎" || grid[13][2].Text != "T" || Row(16) != "• ☑ ok" ||
                    Row(18) != "    •  太字" || grid[20][0].Text != "─" || grid[21][4].Text != "¹")
                    throw new IOException("Incorrect Markdown block decorations");
                if (Row(14) != "▎ │ hint" || Row(17) != "  • ☐   todo" || Row(19) != "  • タブ")
                    throw new IOException($"Markdown marker shifted a tab stop: {Row(14)}, {Row(17)}, {Row(19)}");
                // A host can restart highlighting without inline conceal rules.
                step = Step.Rehighlight;
                rpc.Send("nvim_command", """
                    lua vim.treesitter.stop(0); vim.treesitter.highlighter.new(vim.treesitter.get_parser(0), {queries={markdown_inline='(emphasis) @markup.italic'}}); vim.api.nvim_win_set_cursor(0,{5,0})
                    """);
                break;
            case Step.Rehighlight when grid.Y == 4:
                if (grid[2][18].Text != "d" || grid[4][6].Text != "日" || grid[5][20].Text != "│")
                    throw new IOException("Table exposed formatting after the host replaced the highlighter");
                if (Row(16) != "• ☑ ok" || Row(18) != "    •  太字" ||
                    (grid.Colors(grid[18][7].Style, false).flags & 1) == 0)
                    throw new IOException("List lost its indentation or bold text after the host replaced the highlighter");
                // A filetype plugin can reset window options after ModeChanged.
                step = Step.ListEdit;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_create_autocmd('InsertLeave', {buffer=0, once=true, callback=function() vim.cmd('setlocal conceallevel=0 concealcursor=') end})
                    """);
                rpc.Send("nvim_input", "19GA");
                break;
            case Step.ListEdit when grid.Y == 19 && Row(19) == "  - **タブ**":
                step = Step.ListBack;
                rpc.Send("nvim_input", "!<Esc>");
                break;
            case Step.ListBack when grid.Y == 19 && Row(19) == "  • タブ!":
                if ((grid.Colors(grid[19][4].Style, false).flags & 1) == 0 || Row(18) != "    •  太字")
                    throw new IOException("Leaving Insert lost the list's typography or indentation");
                step = Step.Multiline;
                rpc.Send("nvim_command", """
                    lua
                        vim.cmd('NagiMarkdown')
                        for lhs, direction in pairs({ j = 'down', k = 'up', gj = 'down', gk = 'up' }) do
                            vim.keymap.set('n', lhs, function()
                                return nagi.markdown.scroll_key(direction, #lhs == 2) or lhs
                            end, { buffer = 0, expr = true })
                        end
                        vim.api.nvim_buf_set_lines(0,0,-1,false,{'multiline','','| **Name**<br>名前 | Value |','| --- | --- |','| 日<br/>**本**<br />語 | `<br>` |','','after'})
                        vim.api.nvim_win_set_cursor(0,{1,0})
                        vim.api.nvim_set_hl(0, 'TestTableLine', { bg = 0x123456 })
                        vim.wo.winhighlight = 'CursorLine:TestTableLine'
                        vim.wo.cursorline = true
                        vim.cmd('NagiMarkdown')
                    """.Replace('\n', ' '));
                break;
            case Step.Multiline when grid[0][0].Text == "m" && grid[2][0].Text == "│":
                var borders = Enumerable.Range(0, grid.Width).Where(x => grid[2][x].Text == "│").ToArray();
                foreach (var (row, text) in new[] { (2, "│Name│Value│"), (3, "│名前││"), (5, "│日│<br>│"), (6, "│本││"), (7, "│語││") })
                {
                    if (Row(row).Replace(" ", "") != text || borders.Any(x => grid[row][x].Text != "│"))
                        throw new IOException($"Incorrect multiline table row {row}: {Row(row)}");
                }
                if (grid[4][0].Text != "─" || Row(9) != "after" ||
                    (grid.Colors(grid[3][2].Style, false).flags & 1) == 0 ||
                    (grid.Colors(grid[6][2].Style, false).flags & 1) == 0)
                    throw new IOException("Table continuations lost bold text or shifted adjacent lines");
                step = Step.Down;
                rpc.Send("nvim_input", "5G0j");
                break;
            case Step.Down when grid.Y == 6:
                foreach (int x in new[] { 0, 1, 2, 5, 10, 16, 17 })
                    if (grid.Colors(grid[6][x].Style, false).bg != 0x123456)
                        throw new IOException($"CursorLine missing at column {x} of a table continuation");
                if (grid[grid.Y][grid.X].Text != "本" || Row(5).Replace(" ", "") != "│日│<br>│" ||
                    (grid.Colors(grid[6][grid.X].Style, false).flags & 1) == 0 || Row(9) != "after")
                    throw new IOException("Moving down changed the table or missed its first continuation");
                step = Step.Last;
                rpc.Send("nvim_input", "gj");
                break;
            case Step.Last when grid.Y == 7 && grid[grid.Y][grid.X].Text == "語":
                step = Step.Next;
                rpc.Send("nvim_input", "j");
                break;
            case Step.Next when grid.Y == 8:
                step = Step.Up;
                rpc.Send("nvim_input", "gk");
                break;
            case Step.Up when grid.Y == 7 && grid[grid.Y][grid.X].Text == "語":
                step = Step.Previous;
                rpc.Send("nvim_input", "k");
                break;
            case Step.Previous when grid.Y == 6 && grid[grid.Y][grid.X].Text == "本":
                step = Step.Visual;
                rpc.Send("nvim_input", "v");
                break;
            case Step.Visual when grid.Y == 4 && grid[4][0].Text == "|":
                if (grid[4][grid.X].Text != "本" || Row(2) != "| **Name**<br>名前 | Value |" ||
                    Row(4) != "| 日<br/>**本**<br />語 | `<br>` |")
                    throw new IOException("Visual mode did not select the continuation's source character");
                step = Step.Restore;
                rpc.Send("nvim_input", "<Esc>");
                break;
            case Step.Restore when grid.Y == 6 && grid[grid.Y][grid.X].Text == "本":
                step = Step.Edit;
                rpc.Send("nvim_input", "I");
                break;
            case Step.Edit when grid[2][0].Text == "|" && grid[4][0].Text == "|":
                if (Row(2) != "| **Name**<br>名前 | Value |" || Row(4) != "| 日<br/>**本**<br />語 | `<br>` |" || Row(6) != "after")
                    throw new IOException("Editing a multiline table did not restore its source");
                step = Step.Back;
                rpc.Send("nvim_input", "<Esc>");
                break;
            case Step.Back when grid[2][0].Text == "│":
                if (grid[6][2].Text != "本" || Row(9) != "after")
                    throw new IOException("Missing table continuations after leaving insert mode");
                step = Step.Top;
                rpc.Send("nvim_input", "5G0zt");
                break;
            case Step.Top when grid.Y == 0 && grid[0][2].Text == "日" && ScrollOffset() == 0:
                step = Step.Continuation;
                rpc.Send("nvim_input", "j");
                break;
            case Step.Continuation when grid.Y == 1 && grid[1][grid.X].Text == "本":
                CheckStationaryTable();
                step = Step.Below;
                rpc.Send("nvim_input", "jj");
                break;
            case Step.Below when grid.Y == 3:
                CheckStationaryTable();
                step = Step.Partial;
                rpc.Send("nvim_input", "<C-e>");
                break;
            case Step.Partial when grid.Y == 2 && grid[0][2].Text == "本" && ScrollOffset() == 0:
                step = Step.Return;
                rpc.Send("nvim_input", "k");
                break;
            case Step.Return when grid[grid.Y][grid.X].Text == "語":
                if (grid.Y != 1 || Row(3) != "after" || ScrollOffset() != 0)
                    throw new IOException("Re-entering a partially visible table displaced the top row");
                step = Step.Break;
                rpc.Send("nvim_input", "h");
                break;
            case Step.Break when grid[grid.Y][grid.X].Text != "語":
                if (grid.Y != 0 || grid[0][grid.X].Text != "本" || Row(3) != "after" || ScrollOffset() != 0)
                    throw new IOException("Crossing a hidden break jumped back to the start of the cell");
                step = Step.Media;
                rpc.Send("nvim_command", """
                    lua
                        vim.wo.cursorline = false
                        vim.wo.winhighlight = ''
                        vim.cmd('NagiMarkdown')
                        for _, lhs in ipairs({ 'j', 'k', 'gj', 'gk' }) do
                            vim.keymap.del('n', lhs, { buffer = 0 })
                        end
                        vim.api.nvim_buf_set_lines(0,0,-1,false,{'日 $x^2$.','$x^2$','','$$y^2$$','','![test]('..vim.env.HOME..'/sample.svg)'})
                        vim.api.nvim_win_set_cursor(0,{1,0})
                        vim.cmd('NagiMarkdown')
                    """.Replace('\n', ' '));
                break;
            case Step.Media when Decoration(0, 3) == 16 && Decoration(1) == 16 && Decoration(3) == 16 &&
                                 (Decoration(5) == 16 || Decoration(6) == 16):
                var texture = currentTexture();
                if (cellPixel(texture, 2, Decoration(5) == 16 ? 5 : 6) != 0xff0000 || headingRowHash(texture, 1) == headingRowHash(texture, 2)
                    || headingRowHash(texture, 3) == headingRowHash(texture, 2))
                    throw new IOException("Image or math missing from Metal texture");
                step = Step.Enlarged;
                rpc.Send("nvim_command", """
                    lua
                        local function at(row,col)
                            vim.api.nvim_win_set_cursor(0,{row,col})
                            return nagi.markdown.media_at_cursor()
                        end
                        assert(at(1,3)==nil and at(1,4)=='math' and at(1,8)=='math' and at(1,9)==nil)
                        assert(nagi.markdown.zoom()==false)
                        assert(at(4,0)=='math' and at(6,0)=='image')
                        vim.api.nvim_buf_set_lines(0,0,-1,false,{'![test]('..vim.env.HOME..'/sample.svg)','','body'})
                        vim.cmd('normal! G')
                        nagi.set_font_size(0,nagi.get_font_size(0)*1.125)
                    """.Replace('\n', ' '));
                break;
            case Step.Enlarged:
            case Step.Reduced:
                double scale = step == Step.Enlarged ? 1.125 : 0.875;
                var layer = grid.Layers.FirstOrDefault(w => !w.Floating && w.Scale == scale && w.Width == (int)(w.Columns / scale));
                if (layer == null || (grid.Colors(layer[0][0].Style, false).flags >> 8) != 16) break;
                int seam = previewSeam(currentTexture());
                if (seam >= 0) throw new IOException($"Preview seam at pixel {seam}, scale {scale}");
                if (step == Step.Enlarged)
                {
                    step = Step.Reduced;
                    rpc.Send("nvim_command", "lua nagi.set_font_size(0,nagi.get_font_size(0)/1.125*0.875)");
                    break;
                }
                rpc.Send("nvim_command", "lua nagi.set_font_size(0,nil)");
                step = Step.Animation;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','![gif]('..vim.env.HOME..'/two.gif)','','![webp]('..vim.env.HOME..'/two.webp)'})
                    """);
                break;
            case Step.Animation when Decoration(1) == 16 && Decoration(3) == 16:
                static int Frame(int row)
                {
                    int pixel = cellPixel(currentTexture(), 0, row);
                    return (pixel >> 16 & 255) > 200 ? 1 : (pixel >> 8 & 255) > 200 ? 2 : 0;
                }
                gifColors |= Frame(1);
                webpColors |= Frame(3);
                if (gifColors != 3 || webpColors != 3) break;
                step = Step.Disabled;
                rpc.Send("nvim_command", "NagiMarkdown");
                break;
            case Step.Disabled when grid[1][0].Text == "!" && grid[3][0].Text == "!":
                return true;
        }
        return false;
    }
}
