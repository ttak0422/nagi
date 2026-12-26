using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class CrtCheck : IGuiCheck
{
    [DllImport("MacView")] static extern nint currentFont();
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("MacView")] static extern nint capturePresentation(int enabled);
    [DllImport("TextureProbe")] static extern int checkWindow(int borderless, nint font);
    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern int fencePixel(nint texture, int x, int y, int lower);
    [DllImport("TextureProbe")] static extern int edgePixel(nint texture, int x, int y, int dx, int dy);
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int y);
    [DllImport("TextureProbe")] static extern void pointerEvent(int action, double col, double row);

    // With 10x21 point cells these are 4:3, 1:3 and 16:3 respectively.
    static readonly (int Width, int Height)[] Sizes = [(56, 20), (42, 60), (168, 15)];
    int size;
    enum Step { Start, Green, Afterglow, Settled, Black, Corners, Click, Bloom, Amber, Vignette, Shift,
        Plain, Disabled, Restored, Trail, ClearTrail, Resize, Marker, Hit, Done }
    Step step;
    nint image;
    ulong original;
    public string Status => $"CRT {step}";

    public void Advance(Grid grid, Rpc rpc)
    {
        void Lua(string code) => rpc.Send("nvim_command", "lua " + code);
        int Left(int distance) => edgePixel(image, 40, 15, -distance, 20);
        int Right(int distance) => edgePixel(image, 48, 15, distance - 1, 20);
        switch (step)
        {
            case Step.Start:
                if (!grid.Crt.Enabled || checkWindow(0, currentFont()) == 0)
                    throw new IOException("CRT window did not start with the configured effect");
                image = capturePresentation(1);
                if (image == 0) throw new IOException("Could not capture the CRT drawable");
                step = Step.Green;
                Lua("""
                    nagi.g.cursor_smear = false
                    vim.cmd('set mouse=a nowrap laststatus=0 cmdheight=0 noruler noshowcmd')
                    vim.cmd('highlight Normal guifg=#ffffff guibg=#000000')
                    local lines = vim.fn['repeat']({''}, vim.o.lines)
                    lines[1] = '█' .. string.rep(' ', vim.o.columns - 2) .. '█'
                    lines[#lines] = lines[1]
                    lines[5] = string.rep(' ', 3) .. '████' .. string.rep(' ', 38) .. '████'
                    lines[12] = string.rep(' ', 40) .. '████████'
                    lines[16] = lines[12]
                    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                    vim.api.nvim_win_set_cursor(0, {10, 0})
                    """);
                break;
            case Step.Green when grid.Y == 9 && grid[grid.Height - 1][^1].Text == "█" && grid.MouseEnabled && grid.CrtFadeMs == 0:
                original = headingRowHash(currentTexture(), 15);
                if (cellPixel(currentTexture(), 20, 15) != 0 || cellPixel(image, 20, 15) != grid.Crt.Background)
                    throw new IOException("Expected the CRT background on empty cells only in the drawable");
                int green = cellPixel(image, 44, 15);
                if (cellPixel(currentTexture(), 44, 15) != 0xffffff || (green >> 8 & 255) < 100 ||
                    (green >> 8 & 255) <= (green & 255) || (green & 255) <= green >> 16)
                    throw new IOException($"Expected white source and green CRT, got #{green:x6}");
                step = Step.Afterglow;
                Lua("vim.api.nvim_buf_set_lines(0, 11, 12, false, {''})");
                break;
            case Step.Afterglow when cellPixel(currentTexture(), 44, 11) == 0:
                int glow = cellPixel(image, 44, 11) >> 8 & 255;
                if (glow <= (grid.Crt.Background >> 8 & 255) || glow >= 150)
                    throw new IOException($"Expected fading green above the CRT background, got {glow}");
                step = Step.Settled;
                break;
            case Step.Settled when grid.CrtFadeMs == 0:
                if (cellPixel(image, 44, 11) != grid.Crt.Background) throw new IOException("CRT left a ghost on an idle frame");
                step = Step.Black;
                Lua("nagi.g.crt_background = '#000000'");
                break;
            case Step.Black when grid.Crt.Background == 0:
                if (cellPixel(image, 44, 11) != 0) throw new IOException("CRT did not switch to a black background");
                step = Step.Corners;
                Lua("nagi.g.crt_burn_in = 0; nagi.g.crt_bloom = 0");
                break;
            case Step.Corners when grid.Crt.BurnIn == 0 && grid.Crt.Bloom == 0:
                // Two identical strokes near the left edge and the split at center.
                // Measure their spread independently of where curvature moved them.
                double outer = BeamVariance(3), center = BeamVariance(45);
                if (center is < 0.27 or > 0.4 || Math.Abs(outer - center) > 0.06)
                    throw new IOException($"Uneven CRT beam across splits: {outer:F3} and {center:F3}");
                // At 90x30 the default curvature moves the outer blocks about a column inward.
                foreach (int x in new[] { 1, grid.Width - 2 })
                    if (fencePixel(image, x, 0, 1) == 0 || fencePixel(image, x, grid.Height - 1, 0) == 0)
                        throw new IOException($"Missing curved CRT corner at column {x}");
                step = Step.Click;
                pointerEvent(0, grid.Width - 1.5, 0.75);
                pointerEvent(2, grid.Width - 1.5, 0.75);
                break;
            case Step.Click when grid.Y == 0:
                if (grid.X != grid.Width - 1) throw new IOException($"CRT click landed at column {grid.X}");
                step = Step.Bloom;
                Lua("nagi.g.crt_bloom = nil; nagi.g.crt_curvature = 0");
                break;
            case Step.Bloom when grid.Crt.Curvature == 0:
                int near = Left(1) >> 8 & 255, far = Left(8) >> 8 & 255;
                if (far == 0 || far >= near) throw new IOException($"Expected diffuse CRT glow, got {near} and {far}");
                step = Step.Amber;
                Lua("nagi.g.crt_bloom = 0; nagi.g.crt_color = '#ff8100'");
                break;
            case Step.Amber when grid.Crt.Color == 0xff8100:
                int amber = cellPixel(image, 44, 15);
                // The beam still reaches one pixel outside the stroke without bloom.
                if (amber >> 16 <= (amber >> 8 & 255) || (amber & 255) != 0 || Left(1) == 0 || Left(2) != 0 || Left(8) != 0)
                    throw new IOException($"Expected amber without glow, got #{amber:x6}");
                step = Step.Vignette;
                Lua("nagi.g.crt_color = '#ffffff'; nagi.g.crt_vignette = 1; vim.api.nvim_win_set_cursor(0, {10, 0})");
                break;
            case Step.Vignette when grid.Crt.Vignette == 1 && grid.Y == 9:
                if ((cellPixel(image, 44, 15) & 255) < 245) throw new IOException("Vignette dimmed the center");
                foreach (int x in new[] { 0, grid.Width - 1 })
                    foreach (int y in new[] { 0, grid.Height - 1 })
                        if (cellPixel(currentTexture(), x, y) != 0xffffff || (cellPixel(image, x, y) & 255) >= 225)
                            throw new IOException($"Expected a dimmed CRT corner at ({x},{y})");
                step = Step.Shift;
                Lua("nagi.g.crt_vignette = nil; nagi.g.crt_rgb_shift = 1");
                break;
            case Step.Shift when grid.Crt.RgbShift == 1:
                static int RedMinusBlue(int rgb) => (rgb >> 16) - (rgb & 255);
                if (RedMinusBlue(Left(1)) * RedMinusBlue(Right(1)) >= 0)
                    throw new IOException("Expected opposite red and blue fringes outside the white block");
                step = Step.Plain;
                Lua("nagi.g.crt_rgb_shift = nil");
                break;
            case Step.Plain when grid.Crt.RgbShift == 0:
                if (Left(2) != 0 || Right(2) != 0 || cellPixel(image, 0, 0) != 0xffffff)
                    throw new IOException("Reset left a color fringe or vignette");
                if (headingRowHash(currentTexture(), 15) != original) throw new IOException("CRT altered the source");
                step = Step.Disabled;
                Lua("nagi.g.crt_enabled = false");
                break;
            case Step.Disabled when !grid.Crt.Enabled:
                if (headingRowHash(image, 15) != original) throw new IOException("CRT did not restore original pixels");
                step = Step.Restored;
                Lua("nagi.g.crt_color = nil; nagi.g.crt_background = nil; nagi.g.crt_enabled = nil");
                break;
            case Step.Restored when grid.Crt.Enabled:
                if (cellPixel(image, 44, 15) != 0x0ccc68 || cellPixel(image, 20, 15) != 0x08150e)
                    throw new IOException("CRT did not restore startup colors");
                step = Step.Trail;
                Lua("""
                    nagi.g.crt_bloom = nil
                    nagi.g.cursor_duration = 0.3
                    nagi.g.cursor_smear = true
                    vim.api.nvim_buf_set_lines(0, 9, 10, false, {string.rep(' ', 28) .. 'X'})
                    vim.api.nvim_win_set_cursor(0, {10, 28})
                    """);
                break;
            case Step.Trail when grid.X == 28 && grid.Y == 9:
                if (!grid.Motion.Active || cellPixel(currentTexture(), 14, 9) != 0 ||
                    cellPixel(image, 14, 9) == grid.Crt.Background)
                    throw new IOException("Missing composited CRT cursor trail");
                step = Step.ClearTrail;
                Lua("nagi.g.cursor_smear = false");
                break;
            case Step.ClearTrail when !grid.CursorSettings.Smear:
                if (cellPixel(image, 14, 9) != grid.Crt.Background)
                    throw new IOException("Cached CRT glow survived the cursor trail");
                Lua("nagi.g.crt_bloom = 0; nagi.g.crt_background = '#000000'; nagi.g.crt_curvature = 0.6");
                Resize();
                break;
            case Step.Resize when (grid.Width, grid.Height) == Sizes[size]:
                image = capturePresentation(1);
                if (image == 0) throw new IOException($"Could not capture CRT at {Sizes[size]}");
                step = Step.Marker;
                Lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, {'', '  █     '}); vim.cmd('normal! gg0zt')");
                break;
            case Step.Marker when grid.Y == 0 && grid[1][2].Text == "█":
                // The marker's top edge crosses the upper half of cell (3,1)
                // at each size. Uncorrected warping pushes it past the center.
                if (cellPixel(image, 3, 1) == 0 || fencePixel(image, 3, 1, 0) != 0)
                    throw new IOException($"Wrong CRT curvature at {Sizes[size]}");
                step = Step.Hit;
                pointerEvent(0, 3.5, 1.5);
                pointerEvent(2, 3.5, 1.5);
                break;
            case Step.Hit when grid.X != 0 || grid.Y != 0:
                if ((grid.X, grid.Y) != (2, 1))
                    throw new IOException($"CRT click at {Sizes[size]} landed at ({grid.X},{grid.Y})");
                if (++size < Sizes.Length) { Resize(); break; }
                capturePresentation(0);
                step = Step.Done;
                rpc.Send("nvim_command", "qa!");
                break;
        }

        void Resize()
        {
            step = Step.Resize;
            rpc.Send("nvim_ui_try_resize", width: Sizes[size].Width, height: Sizes[size].Height);
        }
    }

    // The change in intensity across a black-to-white edge gives the beam
    // profile. A cubic B-spline has variance 1/3 pixel squared.
    double BeamVariance(int column)
    {
        int Green(int dx) => edgePixel(image, column, 4, dx, 20) >> 8 & 255;
        int previous = Green(-3);
        double sum = 0, first = 0, second = 0;
        for (int x = -2; x <= 18; x++)
        {
            int current = Green(x);
            int weight = current - previous;
            sum += weight;
            first += x * weight;
            second += x * x * weight;
            previous = current;
        }
        if (sum <= 0) throw new IOException($"Missing CRT stroke at column {column}");
        return second / sum - (first / sum) * (first / sum);
    }

    public void Verify()
    {
        if (step != Step.Done) throw new IOException($"Incomplete {Status}");
        Console.WriteLine("GUI passed (CRT color, background, beam width, afterglow, corners, mouse, bloom, vignette, RGB shift, disable, reset and aspect ratios)");
    }
}
