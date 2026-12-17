using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class DiagramCheck
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int row);

    enum Step { Start, Preview, Source, Edited, Disabled, Sequence, Fence, Light, File, Restore }
    Step step;
    ulong original;
    public string Status => step.ToString();

    static void CheckCode(Grid grid, int row, int keyword, int literal, int bg)
    {
        if (grid.Colors(grid[row][0].Style, false).fg != keyword ||
            grid.Colors(grid[row][11].Style, false).fg != literal ||
            grid.Colors(grid[row + 1][30].Style, false).bg != bg)
            throw new IOException("Unexpected syntax colors or empty line background");
    }

    public bool Advance(Grid grid, Rpc rpc)
    {
        bool preview = grid.Colors(grid[1][0].Style, false).flags >> 8 == 16;
        switch (step)
        {
            case Step.Start:
                step = Step.Preview;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','~~~mermaid','flowchart LR','A --> B','~~~','tail'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Preview when preview:
                original = headingRowHash(currentTexture(), 2);
                if (original == headingRowHash(currentTexture(), 1))
                    throw new IOException("Empty diagram");
                step = Step.Source;
                rpc.Send("nvim_input", "3jA");
                break;
            case Step.Source when grid.Y == 3 && grid[1][0].Text == "~" && grid[3][6].Text == "B":
                step = Step.Edited;
                rpc.Send("nvim_input", " --> C<Esc>");
                break;
            case Step.Edited when preview:
                if (original == headingRowHash(currentTexture(), 2))
                    throw new IOException("Diagram did not change after editing");
                step = Step.Disabled;
                rpc.Send("nvim_command", "NagiMarkdown");
                break;
            case Step.Disabled when grid[1][0].Text == "~" && grid[3][12].Text == "C" && grid[5][0].Text == "t":
                step = Step.Sequence;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','~~~mermaid','sequenceDiagram','participant E as Editor','participant R as Renderer','E->>R: Markdown','R-->>E: Preview','~~~','tail'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Sequence when preview:
                // A two-message sequence should not occupy the full 24-row preview.
                int tail = 8;
                while (tail <= 18 && grid[tail][0].Text != "t") tail++;
                if (tail > 18) throw new IOException("Excess whitespace around sequence diagram");
                rpc.Send("nvim_command", "NagiMarkdown");
                step = Step.Fence;
                rpc.Send("nvim_command", """
                    lua vim.o.background='dark'; vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','~~~lua','local s = "text"','','~~~','tail'}); vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Fence when grid[2][0].Text == "l" && grid.Colors(grid[2][0].Style, false).bg == 0x161b22:
                CheckCode(grid, 2, 0xff7b72, 0xa5d6ff, 0x161b22);
                if (grid.Colors(grid[0][0].Style, false).bg == 0x161b22 ||
                    grid.Colors(grid[5][0].Style, false).bg == 0x161b22)
                    throw new IOException("Code background leaked into prose");
                step = Step.Light;
                rpc.Send("nvim_command", "set background=light");
                break;
            case Step.Light when grid.Colors(grid[2][0].Style, false).bg == 0xf6f8fa:
                CheckCode(grid, 2, 0xcf222e, 0x0a3069, 0xf6f8fa);
                step = Step.File;
                rpc.Send("nvim_command", """
                    lua vim.cmd('NagiMarkdown'); vim.bo.filetype='lua'; vim.api.nvim_buf_set_lines(0,0,-1,false,{'local s = "text"',''}); vim.cmd('NagiCode')
                    """);
                break;
            case Step.File when grid[0][0].Text == "l" && grid.Colors(grid[0][0].Style, false).bg == 0xf6f8fa:
                CheckCode(grid, 0, 0xcf222e, 0x0a3069, 0xf6f8fa);
                step = Step.Restore;
                rpc.Send("nvim_command", "lua vim.cmd('NagiCode'); vim.o.background='dark'");
                break;
            case Step.Restore when grid.Colors(grid[0][0].Style, false).bg != 0xf6f8fa:
                return true;
        }
        return false;
    }
}
