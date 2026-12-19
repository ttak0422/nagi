using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class ZoomCheck
{
    [DllImport("TextureProbe")] static extern int blockWidth(nint texture, int column);
    [DllImport("TextureProbe")] static extern int branchJoins(nint texture, int column, double scale);
    [DllImport("MacView")] static extern nint currentTexture();
    int zoomWindow, floatingWindow;
    enum Step { Start, Split, Enlarged, Floating, Closed, Hidden, Restored, Fractional, Reduced, Reset, Single }
    Step step;
    public string Status => step.ToString();

    public bool Advance(Grid g, Rpc rpc)
    {
        if (step == Step.Start)
        {
            step = Step.Split;
            rpc.Send("nvim_command", """
                lua vim.api.nvim_buf_set_lines(0,0,-1,false,{'█   ', 'cursor'}); vim.cmd('normal! G'); vim.cmd('vsplit')
                """);
        }
        else if (step == Step.Split && g.Layers.Count(w => !w.Floating) == 2 && g.Y == 1)
        {
            zoomWindow = g.Layers.Single(w => !w.Floating && w.Id != g.CursorGrid).Window;
            step = Step.Enlarged;
            rpc.Send("nvim_command", $$"""
                lua local w = {{zoomWindow}}; local base = nagi.get_font_size(0); nagi.set_font_size(w, base*2); assert(nagi.get_font_size(w)==base*2 and nagi.get_font_size(0)==base)
                """);
        }
        else if (step == Step.Enlarged && g.Layers.Any(w => w.Window == zoomWindow && w.Scale == 2 && w.Width == w.Columns / 2))
        {
            foreach (var w in g.Layers.Where(w => !w.Floating))
            {
                int width = blockWidth(currentTexture(), w.Left);
                if (width != (w.Window == zoomWindow ? 2 : 1))
                    throw new IOException($"Unexpected block width {width} at {w.Left}, scale {w.Scale}");
            }
            step = Step.Floating;
            rpc.Send("nvim_command", """
                lua local w = vim.api.nvim_open_win(0,false,{relative='editor',row=0,col=6,width=8,height=3}); nagi.set_font_size(w,nagi.get_font_size(0)*2)
                """);
        }
        else if (step == Step.Floating && g.Layers.Any(w => w.Floating && w.Scale == 2))
        {
            floatingWindow = g.Layers.Single(w => w.Floating && w.Scale == 2).Window;
            if (blockWidth(currentTexture(), 6) != 2)
                throw new IOException("Floating window did not draw at its own scale");
            step = Step.Closed;
            rpc.Send("nvim_command", $"lua vim.api.nvim_win_close({floatingWindow}, true)");
        }
        else if (step == Step.Closed && g.FontSize(floatingWindow) == null && !g.Layers.Any(w => w.Window == floatingWindow))
        {
            if (blockWidth(currentTexture(), 6) != 0)
                throw new IOException("Closed window left stale pixels");
            step = Step.Hidden;
            rpc.Send("nvim_command", "tabnew");
        }
        else if (step == Step.Hidden && !g.Layers.Any(w => w.Window == zoomWindow))
        {
            step = Step.Restored;
            rpc.Send("nvim_command", "tabclose");
        }
        else if (step == Step.Restored && g.Layers.Any(w => w.Window == zoomWindow && w.Scale == 2 && w.Width == w.Columns / 2))
        {
            step = Step.Fractional;
            rpc.Send("nvim_command", $$"""
                lua local h, v = vim.fn.nr2char(0xf5d0), vim.fn.nr2char(0xf5d1)
                vim.api.nvim_buf_set_lines(0,-1,-1,false,{v, '│', v, h..'─'..h})
                local base = nagi.get_font_size(0)
                assert(nagi.get_font_size({{zoomWindow}})==base*2)
                nagi.set_font_size({{zoomWindow}}, base*1.1)
                """);
        }
        else if (step == Step.Fractional && g.Layers.FirstOrDefault(w => w.Window == zoomWindow &&
            w.Scale == 1.1 && w.Width == (int)(w.Columns / w.Scale) && w.Height >= 6 && w[5][0].Text == "\uF5D0") is { } scaled)
        {
            if (branchJoins(currentTexture(), scaled.Left, scaled.Scale) == 0)
                throw new IOException("Gap between graph and box characters at fractional zoom");
            step = Step.Reduced;
            rpc.Send("nvim_command", $$"""
                lua local base = nagi.get_font_size(0); vim.api.nvim_set_current_win({{zoomWindow}}); assert(nagi.get_font_size(0)==base*1.1); nagi.set_font_size(0, base/2)
                """);
        }
        else if (step == Step.Reduced && g.Layers.Any(w => w.Id == g.CursorGrid && w.Window == zoomWindow &&
            w.Scale == 0.5 && w.Width == w.Columns * 2 && w.Height == w.Rows * 2))
        {
            step = Step.Reset;
            rpc.Send("nvim_command", "lua nagi.set_font_size(0, nil)");
        }
        else if (step == Step.Reset && g.Layers.Any(w => w.Window == zoomWindow && w.Scale == 1 && w.Width == w.Columns && g.CursorGrid == w.Id))
        {
            if (blockWidth(currentTexture(), g.Layers.Single(w => w.Window == zoomWindow).Left) != 1)
                throw new IOException("Font reset failed");
            step = Step.Single;
            rpc.Send("nvim_command", "only | %delete _ | set nomodified");
        }
        else if (step == Step.Single && g.Layers.Count(w => !w.Floating) == 1 && g.Y == 0 && g[0][0].Text == " ")
        {
            return true;
        }
        return false;
    }
}
