using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class BackgroundCheck : IGuiCheck
{
    [DllImport("MacView")] static extern nint currentFont();
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern int checkWindow(int borderless, nint font);
    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern int edgePixel(nint texture, int x, int y, int dx, int dy);

    const string FileName = "背景 'test'.png";
    public static void WriteFixture(DirectoryInfo config)
    {
        // 80x40 RGBA. The top has red, green, blue and yellow stripes (10/30/30/10).
        // The bottom is cyan on the left and 50% white on the right.
        File.WriteAllBytes(Path.Combine(config.FullName, FileName), Convert.FromBase64String(
            "iVBORw0KGgoAAAANSUhEUgAAAFAAAAAoCAYAAABpYH0BAAAAaElEQVR42u3QsQkAIAxFwT+6m0dHSCFo4AwvVQq5VFKdnk3ve9c7u1UAAgQIECBAgAABAgQIECBAgAABAgQIECBAgCMA0z5903nr5wACBAgQIECAAAECBAgQIECAAAECBAgQIECAIwA3IBR56P4y3ZgAAAAASUVORK5CYII="));
        File.WriteAllText(Path.Combine(config.FullName, "broken.png"), "not an image");
        File.WriteAllText(Path.Combine(config.FullName, "config.toml"),
            $"[background]\nimage = \"{FileName}\"\nopacity = 0.5");
    }

    enum Step { Start, Cover, Erased, Left, Contain, Stretch, Center, Tile, Hidden,
        Changed, Restored, Split, Scroll, Zoom, Resize, Wide, Tall, Theme, Terminal, Disabled, Done }
    Step step;
    bool scrolling;
    public string Status => $"background {step}";

    public void Advance(Grid grid, Rpc rpc)
    {
        var bg = grid.Wallpaper;
        nint texture = currentTexture();
        void Lua(string code) => rpc.Send("nvim_command", "lua " + code.ReplaceLineEndings(" "));
        void Check(int x, int y, int expected, int? dx = null, int dy = 0)
        {
            int actual = dx is int offset ? edgePixel(texture, x, y, offset, dy) : cellPixel(texture, x, y);
            for (int shift = 0; shift < 24; shift += 8)
                if (Math.Abs((actual >> shift & 255) - (expected >> shift & 255)) > 1)
                    throw new IOException($"{Status}: ({x},{y}) + ({dx},{dy}) expected #{expected:x6}, got #{actual:x6}");
        }

        switch (step)
        {
            case Step.Start:
                if (!bg.Visible || Path.GetFileName(bg.Image) != FileName || checkWindow(0, currentFont()) == 0)
                    throw new IOException("Missing configured background or window");
                step = Step.Cover;
                Lua("""
                    assert(nagi.g.background_image:find("背景 'test'.png",1,true))
                    nagi.g.cursor_smear = false
                    nagi.g.scroll_duration = 0.18
                    vim.cmd('set nowrap laststatus=0 cmdheight=0 noruler noshowcmd')
                    vim.cmd('highlight Normal guifg=#ffffff guibg=#000000')
                    vim.cmd('highlight Solid guibg=#b54a83')
                    local a, lines = vim.api, {}
                    for i=1,100 do lines[i] = ('%02d'):format(i) .. (' '):rep(33) .. 'x' end
                    lines[5] = (' '):rep(20) .. '█'
                    a.nvim_buf_set_lines(0,0,-1,false,lines)
                    a.nvim_buf_set_extmark(0,a.nvim_create_namespace('bg'),4,10,{end_col=15,hl_group='Solid'})
                    a.nvim_win_set_cursor(0,{10,4})
                    """);
                break;
            case Step.Cover when grid.Y == 9 && grid[4][20].Text == "█" && grid.Background == 0:
                // 1800x1260 crops both narrow stripes when centered.
                Check(3, 3, 0x008000);
                Check(86, 3, 0x000080);
                Check(3, 24, 0x008080);
                Check(86, 24, 0x404040);
                Check(12, 4, 0xb54a83);
                Check(20, 4, 0xffffff);
                Check(4, 9, 0xffffff);
                step = Step.Erased;
                Lua("vim.api.nvim_buf_set_lines(0,4,5,false,{vim.fn.getline(4)})");
                break;
            case Step.Erased when grid[4][20].Text == " ":
                // A cached strip replacing a glyph must erase the old pixels.
                Check(12, 4, 0x008000);
                Check(20, 4, 0x008000);
                step = Step.Left;
                Lua("""
                    local g, old = nagi.g, nagi.g.background_image
                    for _,file in ipairs({'missing.png','broken.png'}) do
                      assert(not pcall(function() g.background_image = vim.fs.dirname(old)..'/'..file end))
                      assert(g.background_image == old)
                    end
                    g.background_opacity = 1
                    g.background_position = 'top-left'
                    """);
                break;
            case Step.Left when bg.Position == "top-left":
                Check(3, 3, 0xff0000);
                Check(86, 3, 0x0000ff);
                step = Step.Contain;
                Lua("nagi.g.background_fit = 'contain'");
                break;
            case Step.Contain when bg.Fit == "contain":
                Check(3, 3, 0xff0000);
                Check(86, 3, 0xffff00);
                Check(3, 15, 0x00ffff);
                Check(3, 24, 0);
                step = Step.Stretch;
                Lua("nagi.g.background_fit = 'stretch'");
                break;
            case Step.Stretch when bg.Fit == "stretch":
                Check(3, 3, 0xff0000);
                Check(86, 3, 0xffff00);
                Check(3, 24, 0x00ffff);
                step = Step.Center;
                Lua("nagi.g.background_position = nil; nagi.g.background_fit = 'none'");
                break;
            case Step.Center when bg.Fit == "none":
                Check(45, 15, 0, -41, -10);
                Check(45, 15, 0xff0000, -35, -10);
                Check(45, 15, 0xffff00, 35, -10);
                Check(45, 15, 0x808080, 20, 10);
                step = Step.Tile;
                Lua("nagi.g.background_fit = 'tile'");
                break;
            case Step.Tile when bg.Fit == "tile":
                Check(45, 15, 0xff0000, -35 - 80, -10 - 40);
                Check(45, 15, 0x808080, 20 + 80, 10 + 40);
                step = Step.Hidden;
                Lua("nagi.g.background_opacity = 0");
                break;
            case Step.Hidden when !bg.Visible:
                Check(45, 15, 0, -35, -10);
                step = Step.Changed;
                Lua("""
                    local g, old = nagi.g, nagi.g.background_image
                    assert(not pcall(function() g.background_image = '~/missing.png' end))
                    assert(g.background_image == old)
                    g.background_fit = nil
                    g.background_image = '~/two.gif'
                    g.background_opacity = nil
                    """);
                break;
            case Step.Changed when bg.Visible && bg.Image.EndsWith("two.gif", StringComparison.Ordinal):
                Check(10, 3, 0x800000);
                step = Step.Restored;
                Lua("nagi.g.background_image = nil");
                break;
            case Step.Restored when Path.GetFileName(bg.Image) == FileName:
                Check(3, 3, 0x008000);
                step = Step.Split;
                rpc.Send("nvim_command", "vsplit");
                break;
            case Step.Split when grid.Layers.Count(w => !w.Floating) == 2:
                step = Step.Scroll;
                rpc.Send("nvim_input", "4<C-e>");
                break;
            case Step.Scroll:
                // The wallpaper boundary stays at screen row 15 throughout the scroll.
                Check(6, 14, 0x008000, 0, 2);
                Check(6, 15, 0x008080, 0, 39);
                Check(80, 3, 0x000080);
                if (grid.Layers.Any(w => w.ScrollOffset != 0)) { scrolling = true; break; }
                if (!scrolling) break;
                step = Step.Zoom;
                Lua("nagi.set_font_size(0, nagi.get_font_size(0)*1.25)");
                break;
            case Step.Zoom when grid.Layers.Any(w => w.Scale == 1.25 && w.Width == (int)(w.Columns / w.Scale)):
                Check(6, 14, 0x008000, 0, 2);
                Check(6, 15, 0x008080, 0, 39);
                step = Step.Resize;
                Lua("nagi.set_font_size(0,nil); vim.cmd('only'); nagi.g.background_fit = 'contain'");
                rpc.Send("nvim_ui_try_resize", width: 120, height: 16);
                break;
            case Step.Resize when grid.Width == 120 && grid.Height == 16 && bg.Fit == "contain":
                // This time the spare space is horizontal.
                Check(6, 3, 0);
                Check(30, 3, 0x800000);
                Check(90, 3, 0x808000);
                Check(114, 3, 0);
                step = Step.Wide;
                Lua("nagi.g.background_position = 'bottom-right'; nagi.g.background_fit = nil");
                break;
            case Step.Wide when bg.Fit == "cover":
                // Anchoring the bottom keeps just 72 pixels of the upper half.
                Check(3, 0, 0x800000);
                Check(3, 3, 0x008080);
                step = Step.Tall;
                rpc.Send("nvim_ui_try_resize", width: 36, height: 42);
                break;
            case Step.Tall when grid.Width == 36 && grid.Height == 42:
                // The same anchor now crops horizontally, preserving the right edge.
                Check(3, 3, 0x000080);
                Check(31, 3, 0x808000);
                Check(3, 24, 0x404040);
                step = Step.Theme;
                rpc.Send("nvim_ui_try_resize", width: 120, height: 16);
                Lua("""
                    nagi.g.background_position = nil
                    nagi.g.background_fit = 'contain'
                    vim.cmd('highlight Normal guifg=#ffffff guibg=#202040')
                    """);
                break;
            case Step.Theme when grid.Width == 120 && grid.Background == 0x202040:
                Check(6, 3, 0x202040);
                Check(30, 3, 0x901020);
                step = Step.Terminal;
                Lua("""
                    vim.cmd('enew! | set termguicolors')
                    local chan = vim.api.nvim_open_term(0,{})
                    vim.api.nvim_chan_send(chan, '\27[4;31H\27[48;2;61;122;183m  \27[0mT')
                    """);
                break;
            case Step.Terminal when grid[3][32].Text == "T":
                Check(30, 3, 0x3d7ab7);
                Check(29, 3, 0x901020);
                step = Step.Disabled;
                Lua("nagi.g.background_image = ''");
                break;
            case Step.Disabled when bg.Image == "":
                Check(29, 3, 0x202040);
                Check(30, 3, 0x3d7ab7);
                step = Step.Done;
                rpc.Send("nvim_command", "qa!");
                break;
        }
    }

    public void Verify()
    {
        if (step != Step.Done) throw new IOException($"Incomplete {Status}");
        Console.WriteLine("GUI passed (wallpaper fit, position, alpha, highlights, cache, live changes, scroll, zoom, resize, theme and terminal)");
    }
}
