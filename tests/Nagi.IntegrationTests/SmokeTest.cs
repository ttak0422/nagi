using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class SmokeTest(string mode) : IGuiCheck
{
    [DllImport("MacView")] static extern nint currentFont();
    [DllImport("TextureProbe")] static extern int checkWindow(int borderless, nint font);

    readonly WebCheck web = new(persistent: mode == "full");
    readonly MarkCheck marks = new();
    readonly MouseCheck mouse = new();
    readonly HeadingCheck headings = new(enlargedH5: mode == "none");
    readonly MarkdownCheck markdown = new();
    readonly InlineCheck inline = new();
    readonly DiagramCheck diagrams = new(customTheme: mode == "none");
    readonly ZoomCheck zoom = new();
    readonly FloatCheck floats = new();
    readonly ScrollCheck scroll = new();
    readonly CursorCheck cursor = new();
    int frames;
    readonly GraphicsCheck graphicsCheck = new();
    const int EditCount = 55;
    bool editsComplete;

    public string Status => $"step {frames}, web {web.Status}, marks {marks.Status}, mouse {mouse.Status}, headings {headings.Status}, inline {inline.Status}, markdown {markdown.Status}, diagrams {diagrams.Status}, zoom {zoom.Status}, floats {floats.Status}, scroll {scroll.Status}, cursor {cursor.Status}, graphics {graphicsCheck.Step}";

    public void Advance(Grid g, Rpc rpc)
    {
        // Require a matching redraw before requesting the next edit.
        if (frames == 0)
        {
            if (mode == "none" && !g.GuiFont.StartsWith("PlemolJP Console NF:h15", StringComparison.Ordinal))
                return; // The initial UI flush can precede --cmd.
            if (checkWindow(mode == "none" ? 1 : 0, currentFont()) == 0)
                throw new IOException($"Font, window style, focus or resize failed for {mode}");
            if (mode == "none" ? g.CursorSettings is not { Smear: false, Duration: 0.18, Easing.Name: "linear" }
                : g.CursorSettings is not { Smear: true, Duration: 0.12, Easing: null })
                throw new IOException($"Wrong startup cursor settings for {mode}: {g.CursorSettings}");
            frames = -21;
            web.Open(rpc);
        }
        else if (frames == -21 && web.Advance(g, rpc))
        {
            frames = -25;
            marks.Advance(g, rpc);
        }
        else if (frames == -25 && marks.Advance(g, rpc))
        {
            frames = -20;
            mouse.Advance(g, rpc);
        }
        else if (frames == -20 && mouse.Advance(g, rpc))
        {
            frames = -6;
            headings.Advance(g, rpc);
        }
        else if (frames == -6 && headings.Advance(g, rpc))
        {
            frames = -15;
            inline.Advance(g, rpc);
        }
        else if (frames == -15 && inline.Advance(g, rpc))
        {
            frames = -16;
            markdown.Advance(g, rpc);
        }
        else if (frames == -16 && markdown.Advance(g, rpc))
        {
            frames = -14;
            diagrams.Advance(g, rpc);
        }
        else if (frames == -14 && diagrams.Advance(g, rpc))
        {
            rpc.Send("nvim_command", "bwipeout!");
            frames = -5;
            zoom.Advance(g, rpc);
        }
        else if (frames == -5 && zoom.Advance(g, rpc))
        {
            frames = -22;
            floats.Advance(g, rpc);
        }
        else if (frames == -22 && floats.Advance(g, rpc))
        {
            frames = -23;
            scroll.Advance(g, rpc);
        }
        else if (frames == -23 && scroll.Advance(g, rpc))
        {
            frames = -24;
            cursor.Advance(g, rpc);
        }
        else if (frames == -24 && cursor.Advance(g, rpc))
        {
            frames = -7;
            rpc.Send("nvim_command", "highlight TestCaret guibg=#28c196 guifg=#000000 | set guicursor=n:block-TestCaret,i:ver25-TestCaret,r:hor30-TestCaret");
        }
        else if (frames == -7 && g.Cursor.Visible && g.Cursor.Style.Attribute > 0)
        {
            GraphicsCheck.CheckCursor(g, 100, 100);
            frames = -8;
            rpc.Send("nvim_input", "i");
        }
        else if (frames == -8 && g.Cursor.Visible && g.Cursor.Style.Shape == CursorShape.Vertical)
        {
            GraphicsCheck.CheckCursor(g, 25, 100);
            frames = -9;
            rpc.Send("nvim_input", "<Esc>R");
        }
        else if (frames == -9 && g.Cursor.Visible && g.Cursor.Style.Shape == CursorShape.Horizontal)
        {
            GraphicsCheck.CheckCursor(g, 100, 30);
            frames = -10;
            rpc.Send("nvim_input", "<Esc>");
        }
        else if (frames == -10 && g.Cursor.Visible && g.Cursor.Style.Shape == CursorShape.Block)
        {
            GraphicsCheck.CheckCursor(g, 100, 100);
            frames = -11;
            rpc.Send("nvim_command", """
                lua vim.o.guicursor='n:block,t:ver25-TestCaret'
                vim.cmd('enew')
                local symbols = vim.fn.list2str(vim.fn.range(0xf5d0, 0xf60d))
                vim.fn.jobstart({'/bin/sh','-c',[[printf '\033[38;2;53;188;220m%s\033[0m\r\n\033[0 qA' "$1"; read line; printf '\033[6 qB'; read line]],'sh',symbols},{term=true})
                vim.cmd('startinsert')
                """);
        }
        else if (frames == -11 && g.Cursor.Visible && g[1][0].Text == "A" && g.X == 1 && g.Y == 1 &&
            g.Cursor.Style.Shape == CursorShape.Block)
        {
            GraphicsCheck.CheckBranches(g);
            GraphicsCheck.CheckCursor(g, 100, 100);
            frames = -12;
            rpc.Send("nvim_input", "<CR>");
        }
        else if (frames == -12 && g.Cursor.Visible && g.Y > 0 && g[g.Y][0].Text == "B" && g.X == 1)
        {
            GraphicsCheck.CheckCursor(g, 25, 100);
            frames = -13;
            rpc.Send("nvim_command", "bwipeout! | set guicursor&");
        }
        else if (frames == -13 && g.Cursor.Visible && g.Cursor.Style.Shape == CursorShape.Block && g.X == 0)
        {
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
        Console.WriteLine($"GUI passed ({mode}, web, mouse, headings, markdown, diagrams, window zoom, float borders, smooth scroll, branch symbols, cursor shapes and motion, 55 edits, resize, Kitty graphics, RGB)");
    }
}
