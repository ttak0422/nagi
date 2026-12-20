using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class MouseCheck
{
    [DllImport("TextureProbe")] static extern void pointerEvent(int action, double col, double row);

    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int fencePixel(nint texture, int x, int y, int lower);

    enum Step { Start, Tag, Removed, Chunk, Released, Ready, Click, Drag, Wheel, Done }
    Step step;
    public string Status => step.ToString();

    public bool Advance(Grid g, Rpc rpc)
    {
        switch (step)
        {
            case Step.Start:
                step = Step.Tag;
                rpc.Send("nvim_command", """
                    lua
                    vim.cmd('set mouse=a');
                    vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','ab'});
                    local remove;
                    remove=nagi.tag(0,1,1,{text='RUN',foreground='#ffffff',background='#f28b68',on_click=function(buf,row,col)
                      assert(row==2 and col==1 and vim.api.nvim_buf_get_lines(buf,row,row+1,false)[1]=='ab');
                      remove(); remove(); vim.api.nvim_buf_set_lines(buf,0,1,false,{'ok'})
                    end});
                    nagi.tag(0,0,0,{text='名前',foreground='#8899aa'});
                    nagi.svg(0,0,4,{width=2,source=[[<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><rect width="40" height="40" fill="#31bfac"/></svg>]]});
                    vim.api.nvim_buf_set_lines(0,0,0,false,{'top'})
                    """.Replace('\n', ' '));
                break;
            case Step.Tag when g[2][2].Text == "R" && g[1][1].Text == "名" && (g.Colors(g[1][10].Style, false).flags >> 8) == 17:
                if (fencePixel(currentTexture(), 10, 1, 1) != 0x31bfac)
                    throw new IOException("Inline SVG did not follow its anchor");
                if (g[2][6].Text != "b" || fencePixel(currentTexture(), 1, 2, 1) != 0xf28b68)
                    throw new IOException("Inline tag did not reserve cells or paint its background");
                step = Step.Removed;
                pointerEvent(0, 3.5, 2.5);
                pointerEvent(2, 3.5, 2.5);
                break;
            case Step.Removed when g[0][0].Text == "o" && g[2][1].Text == "b":
                rpc.Send("nvim_command", """
                    lua
                    local api=vim.api; local ns=api.nvim_create_namespace('test.header');
                    local chunk,release;
                    chunk,release=nagi.tag_chunk({text='VIEW',on_click=function(buf)
                      assert(buf==api.nvim_get_current_buf());
                      api.nvim_buf_clear_namespace(buf,ns,0,-1); release(); release();
                      api.nvim_buf_set_lines(buf,0,1,false,{'clicked'})
                    end});
                    api.nvim_buf_set_extmark(0,ns,0,0,{virt_lines={{{'Note '},chunk}},
                      virt_text={{'     '}},virt_text_pos='eol',priority=0});
                    nagi.tag(0,0,0,{text='END',virt_text_pos='eol'});
                    nagi.svg(0,0,0,{width=2,virt_text_pos='eol',source=[[<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><rect width="40" height="40" fill="#31bfac"/></svg>]]})
                    """.Replace('\n', ' '));
                step = Step.Chunk;
                break;
            case Step.Chunk when g[1][6].Text == "V" && g[3][1].Text == "b" &&
                                 g[0][0].Text == "o" && Enumerable.Range(8, 12).Any(i => g[0][i].Text == "E") &&
                                 Enumerable.Range(8, 12).Any(i => (g.Colors(g[0][i].Style, false).flags >> 8) == 18):
                step = Step.Released;
                pointerEvent(0, 7.5, 1.5);
                pointerEvent(2, 7.5, 1.5);
                break;
            case Step.Released when g[0][0].Text == "c" && g[2][1].Text == "b":
                rpc.Send("nvim_command", "bwipeout!");
                step = Step.Ready;
                rpc.Send("nvim_command", """
                    lua vim.cmd('set mouse=a mousescroll=ver:1,hor:1'); vim.api.nvim_buf_set_lines(0,0,-1,false,vim.tbl_map(function(i) return string.format('%02d abcdef',i) end,vim.fn.range(1,80))); vim.api.nvim_win_set_cursor(0,{1,0})
                    """);
                break;
            case Step.Ready when g.MouseEnabled && g[0][1].Text == "1" && g[2][1].Text == "3":
                step = Step.Click;
                pointerEvent(0, 3.5, 2.5);
                break;
            case Step.Click when g.X == 3 && g.Y == 2:
                step = Step.Drag;
                pointerEvent(1, 6.5, 2.5);
                break;
            case Step.Drag when g.X == 6 && g.Y == 2 && g[2][4].Style != g[2][1].Style:
                step = Step.Wheel;
                pointerEvent(2, 6.5, 2.5);
                pointerEvent(3, 6.5, 2.5);
                pointerEvent(3, 6.5, 2.5);
                break;
            case Step.Wheel when g[0][1].Text == "2":
                step = Step.Done;
                rpc.Send("nvim_input", "<Esc>");
                break;
            case Step.Done when g[1][4].Style == g[1][1].Style:
                rpc.Send("nvim_command", "set mousescroll& mouse& | bwipeout!");
                return true;
        }
        return false;
    }
}
