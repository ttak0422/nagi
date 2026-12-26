using System.Runtime.InteropServices;
using Nagi.Neovim;
using Nagi.Rendering;

namespace Nagi.IntegrationTests;

sealed class FloatCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int edgePixel(nint texture, int x, int y, int dx, int dy);
    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int row);

    const int Border = 0x22cbaf, Panel = 0x553078;
    enum Step { Start, Custom, None, Solid, Shadow, Single, Rounded, Overlap, Bold, Closed }
    Step step;
    public string Status => step.ToString();
    ulong[] backdrop = [];

    void Restored(int top)
    {
        // Include the shadow on the adjacent rows when moving or closing the float.
        for (int row = top - 1; row <= top + 5; row++)
            if (headingRowHash(currentTexture(), row) != backdrop[row])
                throw new IOException($"Floating window left stale pixels on row {row}");
    }

    void CheckFrame(WindowGrid w, ReadOnlySpan<int> stroke)
    {
        var texture = currentTexture();
        int x = w.Left, y = w.Top, right = x + w.Width, bottom = y + w.Height;
        for (int i = 0; i < stroke.Length; i++)
            if (edgePixel(texture, x, y + 2, i, 0) != stroke[i] || edgePixel(texture, right, y + 2, -1 - i, 0) != stroke[i] ||
                edgePixel(texture, x + 2, y, 0, i) != stroke[i] || edgePixel(texture, x + 2, bottom, 0, -1 - i) != stroke[i])
                throw new IOException($"{step} float has incorrect stroke color at pixel {i}");
        if (cellPixel(texture, x, y + 2) != Panel)
            throw new IOException($"{step} float retained the old border glyph");
        bool WrongCorner(int pixel) => step == Step.Rounded ? pixel is Panel or Border : pixel != Border;
        if (WrongCorner(edgePixel(texture, x, y, 0, 0)) || WrongCorner(edgePixel(texture, right, bottom, -1, -1)))
            throw new IOException($"{step} float has incorrect corners");
        if (headingRowHash(texture, bottom) == backdrop[bottom])
            throw new IOException($"{step} float did not cast a shadow below the window");
        if (step == Step.Overlap) return; // The front window has no labels.

        // Solid blocks give deterministic ink even with different fonts. A box
        // character in a title must survive suppression of the adjacent border.
        void CheckLabel(int row, int color)
        {
            int col = 0;
            while (col < w.Width && w[row][col].Text != "█") col++;
            if (col == w.Width || cellPixel(texture, x + col, y + row) != color ||
                row == 0 && cellPixel(texture, x + col - 1, y) != color)
                throw new IOException($"{step} float lost its title or footer ink on row {row}");
        }
        CheckLabel(0, 0xf7c830);
        CheckLabel(w.Height - 1, 0x38c0fa);
    }

    // A cursor blink or an edit behind the float may touch only the shadow.
    static void CheckPartialRedraw(Grid grid, WindowGrid w)
    {
        foreach (int row in new[] { w.Top - 1, w.Top, w.Top + 2, w.Top + w.Height })
        {
            var hash = headingRowHash(currentTexture(), row);
            Array.Clear(grid.Dirty);
            grid.Dirty[row] = true;
            FrameRenderer.Present(grid, repaint: true, waitForCompletion: true);
            if (headingRowHash(currentTexture(), row) != hash)
                throw new IOException($"Partial redraw changed the floating window on row {row}");
        }
    }

    public bool Advance(Grid grid, Rpc rpc)
    {
        var w = grid.Layers.FirstOrDefault(layer => layer.Floating && layer.Window > 0);
        var front = grid.Layers.FirstOrDefault(layer => layer.Floating && layer.Left == 21);
        switch (step)
        {
            case Step.Start:
                backdrop = Enumerable.Range(0, 17).Select(row => headingRowHash(currentTexture(), row)).ToArray();
                step = Step.Custom;
                rpc.Send("nvim_command", """
                    lua
                        local a = vim.api
                        a.nvim_set_hl(0, 'TestPanel', { bg = 0x553078 })
                        a.nvim_set_hl(0, 'TestEdge', { fg = 0x22cbaf, bg = 0x553078 })
                        a.nvim_set_hl(0, 'TestTitle', { fg = 0xf7c830 })
                        a.nvim_set_hl(0, 'TestFooter', { fg = 0x38c0fa })
                        a.nvim_set_hl(0, 'FloatShadow', { bg = 0xb61426, blend = 40 })
                        local buf = a.nvim_create_buf(false, true)
                        vim.bo[buf].bufhidden = 'wipe'
                        local win = a.nvim_open_win(buf, false, { relative='editor', row=3, col=6,
                            width=16, height=3, style='minimal', border={'█'} })
                        vim.wo[win].winhighlight = 'NormalFloat:TestPanel,FloatBorder:TestEdge'
                    """.Replace('\n', ' '));
                break;
            case Step.Custom when w is { Width: 18 } && w[0][0].Text == "█":
                if (edgePixel(currentTexture(), w.Left, w.Top, 0, 0) != Border ||
                    cellPixel(currentTexture(), w.Left, w.Top + 2) != Border)
                    throw new IOException("Custom border was replaced");
                step = Step.None;
                rpc.Send("nvim_command", $$"""lua vim.api.nvim_win_set_config({{w.Window}}, {border='none'})""");
                break;
            case Step.None when w is { Width: 16 }:
                if (edgePixel(currentTexture(), w.Left, w.Top, 0, 0) != Panel ||
                    headingRowHash(currentTexture(), w.Top + w.Height) != backdrop[w.Top + w.Height])
                    throw new IOException("Borderless float was decorated");
                step = Step.Solid;
                rpc.Send("nvim_command", $$"""lua vim.api.nvim_win_set_config({{w.Window}}, {border='solid'})""");
                break;
            case Step.Solid when w is { Width: 18, Height: 5 }:
                if (edgePixel(currentTexture(), w.Left, w.Top, 0, 0) != Panel ||
                    cellPixel(currentTexture(), w.Left + 17, w.Top + 4) != Panel ||
                    headingRowHash(currentTexture(), w.Top + w.Height) == backdrop[w.Top + w.Height])
                    throw new IOException("Solid float lost its blank border cells or shadow");
                step = Step.Shadow;
                rpc.Send("nvim_command", $$"""lua vim.api.nvim_win_set_config({{w.Window}}, {border='shadow'})""");
                break;
            case Step.Shadow when w is { Width: 17, Height: 4 }:
                var texture = currentTexture();
                int right = w.Left + w.Width, bottom = w.Top + w.Height;
                if (edgePixel(texture, w.Left, w.Top, 0, 0) != Panel ||
                    edgePixel(texture, right - 1, w.Top + 1, 1, 0) == edgePixel(texture, right, w.Top + 1, -1, 0) ||
                    edgePixel(texture, w.Left + 2, bottom - 1, 0, 1) == edgePixel(texture, w.Left + 2, bottom, 0, -1))
                    throw new IOException("Shadow margins were filled uniformly or the panel acquired a stroke");
                step = Step.Single;
                rpc.Send("nvim_command", $$$"""
                    lua vim.api.nvim_win_set_config({{{w.Window}}}, {border='single', title={{'─█─','TestTitle'}}, title_pos='center', footer={{'█','TestFooter'}}, footer_pos='center'})
                    """);
                break;
            case Step.Single when w is { Width: 18 } && w[0][0].Text == "┌":
                CheckFrame(w, [Border, Panel]);
                CheckPartialRedraw(grid, w);
                step = Step.Rounded;
                rpc.Send("nvim_command", $$"""lua vim.api.nvim_win_set_config({{w.Window}}, {relative='editor',row=11,col=6,border='rounded'})""");
                break;
            case Step.Rounded when w is { Top: 11 } && w[0][0].Text == "╭":
                Restored(3);
                CheckFrame(w, [Border, Panel]);
                step = Step.Overlap;
                rpc.Send("nvim_command", $$"""
                    lua
                        local a, back = vim.api, {{w.Window}}
                        a.nvim_win_set_config(back, {border='bold'})
                        local top = a.nvim_open_win(a.nvim_win_get_buf(back), false, {relative='editor',
                            row=11, col=21, width=16, height=3, style='minimal', border='double', zindex=60})
                        vim.wo[top].winhighlight = vim.wo[back].winhighlight
                    """.Replace('\n', ' '));
                break;
            case Step.Overlap when w != null && w[0][0].Text == "┏" && front != null && front[0][0].Text == "╔":
                CheckFrame(front, [Border, Panel, Panel, Border, Panel]);
                if (edgePixel(currentTexture(), w.Left, w.Top + 2, 1, 0) != Border ||
                    edgePixel(currentTexture(), w.Left + w.Width, w.Top + 2, -1, 0) != Panel)
                    throw new IOException("Overlapping floats were not composited in stacking order");
                step = Step.Bold;
                rpc.Send("nvim_command", $"lua vim.api.nvim_win_close({front.Window}, true)");
                break;
            case Step.Bold when front == null && w != null:
                CheckFrame(w, [Border, Border, Panel]);
                step = Step.Closed;
                rpc.Send("nvim_command", $"lua vim.api.nvim_win_close({w.Window}, true)");
                break;
            case Step.Closed when w == null:
                Restored(11);
                return true;
        }
        return false;
    }
}
