using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class MouseCheck
{
    [DllImport("TextureProbe")] static extern void pointerEvent(int action, double col, double row);

    enum Step { Start, Ready, Click, Drag, Wheel, Done }
    Step step;
    public string Status => step.ToString();

    public bool Advance(Grid g, Rpc rpc)
    {
        switch (step)
        {
            case Step.Start:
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
