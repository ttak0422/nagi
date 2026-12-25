using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class ScrollCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int edgePixel(nint texture, int x, int y, int dx, int dy);
    [DllImport("TextureProbe")] static extern void pointerEvent(int action, double col, double row);

    const int Odd = 0xe05c74, Even = 0x43a0d4, Edge = 0xf7c830;
    enum Step { Start, Ready, Split, Float, Reverse, Instant, Closed }
    Step step;
    bool interpolated;
    public string Status => step.ToString();

    // Sample the two ends of each viewport. A sub-cell translation must
    // expose the next stripe without losing the previous one or leaving gaps.
    static void CheckBands(WindowGrid w, int upper, int lower)
    {
        int inset = w.Floating ? 1 : 0;
        int x = w.Left + 5, y = w.Top + inset, last = w.Height - 2 * inset - 1;
        int Color(int first) => last % 2 == 0 ? first : first == Odd ? Even : Odd;
        var texture = currentTexture();
        if (edgePixel(texture, x, y, 0, 0) != upper || edgePixel(texture, x, y + 1, 0, -1) != lower ||
            edgePixel(texture, x, y + last, 0, 0) != Color(upper) ||
            edgePixel(texture, x, y + last + 1, 0, -1) != Color(lower))
            throw new IOException($"Wrong scroll pixels in grid {w.Id} at offset {w.ScrollOffset}");
        // Identical text with alternating foreground colors crosses the
        // boundary between two cached strips. Check both sides of the seam.
        if (!w.Floating)
            for (int dx = -1; dx <= 0; dx++)
                if (edgePixel(texture, w.Left + 32, y, dx, 0) != upper ||
                    edgePixel(texture, w.Left + 32, y + 1, dx, -1) != lower)
                    throw new IOException($"Wrong scroll glyphs in grid {w.Id} at offset {w.ScrollOffset}");
        if (w.Floating && (edgePixel(texture, x, w.Top, 0, 0) != Edge ||
            edgePixel(texture, x, w.Top + w.Height, 0, -1) != Edge))
            throw new IOException("Scrolling displaced the float border");
    }

    public bool Advance(Grid grid, Rpc rpc)
    {
        if (step == Step.Start)
        {
            step = Step.Ready;
            rpc.Send("nvim_command", """
                lua
                    nagi.g.scroll_easing = 'spring'
                    nagi.g.scroll_duration = 0.125
                    local a = vim.api
                    vim.cmd('tabnew | setlocal bufhidden=wipe nowrap | set mouse=a mousescroll=ver:1,hor:1')
                    local ns = a.nvim_create_namespace('test.scroll')
                    a.nvim_set_hl(0, 'ScrollOdd', {bg=0xe05c74})
                    a.nvim_set_hl(0, 'ScrollEven', {bg=0x43a0d4})
                    a.nvim_set_hl(0, 'ScrollEdge', {fg=0xf7c830})
                    a.nvim_set_hl(0, 'InkOdd', {fg=0xe05c74})
                    a.nvim_set_hl(0, 'InkEven', {fg=0x43a0d4})
                    local lines = vim.tbl_map(function(i) return string.format('%02d%29s██', i, 'x') end, vim.fn.range(1, 80))
                    a.nvim_buf_set_lines(0,0,-1,false,lines)
                    for i=1,#lines do
                        a.nvim_buf_set_extmark(0,ns,i-1,0,{end_col=10,hl_group=i%2==1 and 'ScrollOdd' or 'ScrollEven'})
                        a.nvim_buf_set_extmark(0,ns,i-1,31,{end_col=#lines[i],hl_group=i%2==1 and 'InkOdd' or 'InkEven'})
                    end
                    vim.cmd('vsplit')
                    local win = a.nvim_open_win(0,false,{relative='editor',row=5,col=12,width=16,height=5,
                        style='minimal',border='single'})
                    vim.wo[win].winhighlight = 'FloatBorder:ScrollEdge'
                    vim.wo[win].wrap = false
                """.Replace('\n', ' '));
            return false;
        }
        var panel = grid.Layers.FirstOrDefault(w => w.Floating && w.Window > 0);
        if (step == Step.Closed)
            return grid.Scroll == default && panel == null && grid.Layers.Count(w => !w.Floating) == 1 && grid.Y == 0;
        var split = grid.Layers.FirstOrDefault(w => !w.Floating && w.Id == grid.CursorGrid);
        var peer = grid.Layers.FirstOrDefault(w => !w.Floating && w.Id != grid.CursorGrid);
        if (panel == null || split == null || peer == null || !grid.MouseEnabled) return false;
        CheckBands(peer, Odd, Odd);
        if (step == Step.Ready)
        {
            if (!grid.Scroll.Easing.IsSpring || grid.Scroll.Duration != 0.125)
                throw new IOException("Scroll settings did not reach the GUI");
            CheckBands(split, Odd, Odd);
            CheckBands(panel, Odd, Odd);
            step = Step.Split;
            rpc.Send("nvim_input", "<C-e>");
            return false;
        }
        if (step == Step.Instant)
        {
            if (split[0][1].Text != "2") return false;
            if (grid.Scroll.Duration != 0 || split.ScrollOffset != 0)
                throw new IOException($"Instant scroll: duration {grid.Scroll.Duration}, offset {split.ScrollOffset}");
            CheckBands(split, Even, Even);
            step = Step.Closed;
            rpc.Send("nvim_command", "lua nagi.g.scroll_duration = nil; nagi.g.scroll_easing = nil; vim.cmd('tabclose! | set mouse& mousescroll&')");
            return false;
        }

        bool reverse = step == Step.Reverse;
        int stationary = step == Step.Split ? Odd : Even;
        CheckBands(step == Step.Float ? split : panel, stationary, stationary);
        var target = step == Step.Float ? panel : split;
        int inset = target.Floating ? 1 : 0;
        if (target[inset][inset + 1].Text != (reverse ? "1" : "2")) return false;
        if (target.ScrollOffset != 0)
        {
            double offset = reverse ? -target.ScrollOffset : target.ScrollOffset;
            if (offset is > 0.05 and < 0.95)
            {
                CheckBands(target, Odd, Even);
                // Hit-test the part of the translated row across a cell boundary.
                double y = target.Top + inset + 1 + target.ScrollOffset / 2;
                var hit = grid.Mouse.Locate(target.Left + 5.5, y);
                if (hit.Grid != target.Id || hit.Row != inset + (reverse ? 1 : 0))
                    throw new IOException($"{step} pointer did not follow the visible row");
                interpolated = true;
            }
            return false;
        }
        if (!interpolated) throw new IOException($"{step} scroll skipped intermediate pixels");
        interpolated = false;
        int final = reverse ? Odd : Even;
        CheckBands(target, final, final);
        if (step == Step.Split)
        {
            step = Step.Float;
            // Two precise half-cell events must scroll only the hovered float.
            pointerEvent(3, panel.Left + 4.5, panel.Top + 2.5);
            if (grid.Mouse.Trackpad is not { Remainder: 0.5 } sample || sample.Grid != panel.Id)
                throw new IOException("The float did not receive its fractional trackpad delta");
            pointerEvent(3, panel.Left + 4.5, panel.Top + 2.5);
        }
        else if (step == Step.Float)
        {
            step = Step.Reverse;
            rpc.Send("nvim_input", "<C-y>");
        }
        else
        {
            step = Step.Instant;
            // nvim_input is a fast RPC and can overtake a queued nvim_command.
            rpc.Send("nvim_command", "lua nagi.g.scroll_duration = 0; vim.cmd('normal! ' .. string.char(5))");
        }
        return false;
    }
}
