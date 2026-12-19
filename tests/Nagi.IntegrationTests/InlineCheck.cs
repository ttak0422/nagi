using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class InlineCheck
{
    enum Step { Start, Preview, Edit, Back, Disabled }
    Step step;
    public string Status => step.ToString();

    public bool Advance(Grid grid, Rpc rpc)
    {
        switch (step)
        {
            case Step.Start:
                step = Step.Preview;
                rpc.Send("nvim_command", """
                    lua vim.o.background='dark'; vim.api.nvim_set_hl(0,'@markup.raw.markdown_inline',{bg=0x374458}); vim.api.nvim_set_hl(0,'@markup.link.label.markdown_inline',{fg=0x61dbef,underline=true}); vim.wo.conceallevel=0; vim.wo.concealcursor=''; vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','**a** `あ` ~~b~~ *c* [link](https://example.com)!','~~~text','**raw**','~~~'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Preview when grid[1][0].Text == "a":
                int Flags(int x) => grid.Colors(grid[1][x].Style, false).flags;
                if ((Flags(0) & 1) == 0 || grid[1][2].Text != "あ" || grid[1][3].Text != "" ||
                    grid.Colors(grid[1][2].Style, false).bg != 0x374458 ||
                    (Flags(5) & 8) == 0 || (Flags(7) & 2) == 0 || (Flags(9) & 4) == 0 ||
                    grid.Colors(grid[1][9].Style, false).fg != 0x61dbef || grid[1][9].Text != "l" || grid[1][13].Text != "!" || grid[3][2].Text != "*")
                    throw new IOException("Incorrect inline styles, concealment or fenced text");
                step = Step.Edit;
                rpc.Send("nvim_input", "jI");
                break;
            case Step.Edit when grid.Y == 1 && grid[1][0].Text == "*":
                step = Step.Back;
                rpc.Send("nvim_input", "<Esc>k");
                break;
            case Step.Back when grid.Y == 0 && grid[1][0].Text == "a":
                step = Step.Disabled;
                rpc.Send("nvim_command", """
                    lua vim.cmd('NagiMarkdown'); if vim.wo.conceallevel==0 and vim.wo.concealcursor=='' then vim.api.nvim_set_current_line('ok') end
                    """);
                break;
            case Step.Disabled when grid[0][0].Text == "o" && grid[1][0].Text == "*":
                return true;
        }
        return false;
    }
}
