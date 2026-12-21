using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class MarkdownCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int row);

    [DllImport("TextureProbe")] static extern int previewSeam(nint texture);

    enum Step { Start, Table, Rehighlight, Multiline, Edit, Back, Media, Enlarged, Reduced, Animation, Disabled }
    Step step;
    int gifColors, webpColors;
    public string Status => step.ToString();

    public bool Advance(Grid grid, Rpc rpc)
    {
        int Decoration(int row, int col = 0) => grid.Colors(grid[row][col].Style, false).flags >> 8;
        string Row(int row) => string.Concat(grid[row].ToArray().Select(c => c.Text)).TrimEnd();
        switch (step)
        {
            case Step.Start:
                step = Step.Table;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','','| abc | **d** |','|:---:|----:|','| *日* | aa |','| かきくけこ | [link](https://example.com) |','','Title','===','','###### Small','','> [!TIP]','> hint','','- [x] ok','- [ ] todo','','---','','text[^1]','','[^1]: note'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Table when grid[2][0].Text == "│":
                foreach (int row in new[] { 2, 4, 5 })
                    if (grid[row][13].Text != "│" || grid[row][20].Text != "│")
                        throw new IOException("Table columns do not align");
                if (grid[2][18].Text != "d" || grid[4][6].Text != "日" || grid[3][0].Text != "─" ||
                    Decoration(7) != 1 || Decoration(8) != 9 || Decoration(10) != 6 || Decoration(11) != 14 ||
                    grid[13][0].Text != "▎" || grid[13][2].Text != "T" || grid[16][0].Text != "•" ||
                    grid[16][2].Text != "☑" || grid[17][2].Text != "☐" || grid[19][0].Text != "─" ||
                    grid[21][4].Text != "¹")
                    throw new IOException("Incorrect Markdown block decorations");
                // A host can restart highlighting without inline conceal rules.
                step = Step.Rehighlight;
                rpc.Send("nvim_command", """
                    lua vim.treesitter.stop(0); vim.treesitter.highlighter.new(vim.treesitter.get_parser(0), {queries={markdown_inline='(emphasis) @markup.italic'}}); vim.api.nvim_win_set_cursor(0,{5,0})
                    """);
                break;
            case Step.Rehighlight when grid.Y == 4:
                if (grid[2][18].Text != "d" || grid[4][6].Text != "日" || grid[5][20].Text != "│")
                    throw new IOException("Table exposed formatting after the host replaced the highlighter");
                step = Step.Multiline;
                rpc.Send("nvim_command", """
                    lua vim.cmd('NagiMarkdown'); vim.api.nvim_buf_set_lines(0,0,-1,false,{'multiline','','| Name<br>名前 | Value |','| --- | --- |','| 日<br/>**本**<br />語 | `<br>` |','','after'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.cmd('NagiMarkdown')
                    """);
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
                step = Step.Edit;
                rpc.Send("nvim_input", "5GI");
                break;
            case Step.Edit when grid[2][0].Text == "|" && grid[4][0].Text == "|":
                if (Row(2) != "| Name<br>名前 | Value |" || Row(4) != "| 日<br/>**本**<br />語 | `<br>` |" || Row(6) != "after")
                    throw new IOException("Editing a multiline table did not restore its source");
                step = Step.Back;
                rpc.Send("nvim_input", "<Esc>");
                break;
            case Step.Back when grid[2][0].Text == "│":
                if (grid[6][2].Text != "本" || Row(9) != "after")
                    throw new IOException("Missing table continuations after leaving insert mode");
                step = Step.Media;
                rpc.Send("nvim_command", """
                    lua vim.cmd('NagiMarkdown'); vim.api.nvim_buf_set_lines(0,0,-1,false,{'日 $x^2$.','$x^2$','','$$y^2$$','','![test]('..vim.env.HOME..'/sample.svg)'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.cmd('NagiMarkdown')
                    """);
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
