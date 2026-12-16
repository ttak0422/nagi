using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class SmokeTest(string mode)
{
    [DllImport("MacView")] static extern nint currentFont();
    [DllImport("TextureProbe")] static extern int checkWindow(int borderless, nint font);

    [DllImport("TextureProbe")] static extern double pointSize(nint font);
    int frames;
    readonly GraphicsCheck graphicsCheck = new();
    const int EditCount = 55;
    bool editsComplete;

    public string Status => $"step {frames}, graphics {graphicsCheck.Step}";

    public void Advance(Grid g, Rpc rpc)
    {
        // Require a matching redraw before requesting the next edit.
        if (frames == 0)
        {
            if (mode == "none" && !g.GuiFont.StartsWith("PlemolJP Console NF:h15", StringComparison.Ordinal))
                return; // The initial UI flush can precede --cmd.
            if (checkWindow(mode == "none" ? 1 : 0, currentFont()) == 0)
                throw new IOException($"Font, window style, focus or resize failed for {mode}");
            frames = -5;
            rpc.Send("nvim_command", "lua nagi.set_font_size(0, 18)");
        }
        else if (frames == -5 && g.FontSizeOverride == 18)
        {
            if (pointSize(currentFont()) != 18)
                throw new IOException("Font enlargement failed");
            frames = -6;
            rpc.Send("nvim_command", "lua nagi.set_font_size(0, nil)");
        }
        else if (frames == -6 && g.FontSizeOverride is null)
        {
            if (pointSize(currentFont()) != (mode == "none" ? 15 : 16))
                throw new IOException("Font scale did not return to its base size");
            frames = 1;
            rpc.Send("nvim_input", "i日<Esc>");
        }
        else if (frames == -1 && g.Width == 80 && g.Height == 24)
        {
            frames = -4;
            rpc.Send("nvim_command", "call setline(1, ['  │║█', '──┤║█', '  │║█', 'cursor']) | normal! G");
        }
        else if (frames == -4 && g[1][2].Text == "┤" && g.Y == 3)
        {
            GraphicsCheck.CheckLines();
            frames = -2;
            rpc.Send("nvim_command", "call setline(1, map(range(1, 100), 'string(v:val)')) | normal! Gzt");
        }
        else if (frames == -2 && g[g.Y] is [{ Text: "1" }, { Text: "0" }, { Text: "0" }, ..])
        {
            frames = -3;
            graphicsCheck.Advance(g, rpc);
        }
        else if (frames == -3) graphicsCheck.Advance(g, rpc);
        else if (frames > 0 && g.Cells[0].Text == "日" && g.Cells[1].Text == "")
        {
            int count = frames - 1;
            if (count == 0 && !GraphicsCheck.HasInk()) throw new IOException("First glyph is blank");
            if (count > 0 && g.Cells[count+1].Text != "x") return;
            if (count == EditCount)
            {
                editsComplete = true;
                frames = -1;
                rpc.Send("nvim_ui_try_resize", width:80, height:24);
                return;
            }
            frames++;
            rpc.Send("nvim_input", "Ax<Esc>");
        }
    }

    public void Verify()
    {
        if (!graphicsCheck.Done || !editsComplete) throw new IOException("Incomplete smoke test");
        Console.WriteLine($"GUI passed ({mode}, 55 edits, resize, Kitty graphics, RGB)");
    }
}
