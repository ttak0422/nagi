using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class PdfCheck : IGuiCheck
{
    [DllImport("TextureProbe")] static extern int writePdfFixture();
    [DllImport("TextureProbe")] static extern State pdfState();
    [DllImport("TextureProbe")] static extern void pdfClickSecondLine();

    enum State { Hidden, Loading, FirstLine, SecondLine, FirstMatch, SecondMatch, Selected }
    enum Step { Open, Ready, Down, Up, Click, Search, Next, Visual, Paste, Delete, Invalid, Done }
    Step step;
    State state;
    public string Status => $"PDF {step}, native view {state}";

    public void Advance(Grid grid, Rpc rpc)
    {
        state = pdfState();
        if ((int)state < 0) throw new IOException($"Invalid {Status}");
        switch (step)
        {
            case Step.Open:
                if (writePdfFixture() == 0) throw new IOException("Could not create PDF fixture");
                step = Step.Ready;
                rpc.Send("nvim_command", """
                    lua local api, path = vim.api, vim.env.NAGI_PDF_FIXTURE
                    local source = api.nvim_get_current_win()
                    local buffers = api.nvim_list_bufs()
                    assert(not pcall(nagi.pdf.open, path .. '.missing'))
                    assert(vim.deep_equal(buffers, api.nvim_list_bufs()) and #api.nvim_list_wins() == 1)
                    vim.cmd('NagiPdf ' .. vim.fn.fnameescape(path))
                    vim.g.pdf_buf = api.nvim_get_current_buf()
                    assert(vim.bo.filetype == 'nagipdf' and vim.bo.readonly and not vim.bo.modifiable)
                    -- Request more presentations while PDFKit catches up, without moving the PDF cursor.
                    local tick = 0
                    vim.fn.timer_start(40, function()
                      tick = tick + 1
                      vim.wo[source].statusline = tostring(tick)
                    end, {['repeat']=-1})
                    """);
                break;
            // PDFKit may already have a document before its text reaches Neovim.
            case Step.Ready when state == State.FirstLine &&
                grid.Layers.Any(w => w.Id == grid.CursorGrid && w.Left > 0 && w.Height > 1 && w[1][0].Text == "B"):
                step = Step.Down;
                rpc.Send("nvim_input", "j");
                break;
            case Step.Down when state == State.SecondLine:
                step = Step.Up;
                rpc.Send("nvim_input", "k");
                break;
            case Step.Up when state == State.FirstLine:
                step = Step.Click;
                pdfClickSecondLine();
                break;
            case Step.Click when state == State.SecondLine:
                step = Step.Search;
                rpc.Send("nvim_input", "/検索語<CR>");
                break;
            case Step.Search when state == State.FirstMatch:
                step = Step.Next;
                rpc.Send("nvim_input", "n");
                break;
            case Step.Next when state == State.SecondMatch:
                step = Step.Visual;
                // From the final character, iw changes only the Visual anchor.
                rpc.Send("nvim_input", "2lviw");
                break;
            case Step.Visual when state == State.Selected:
                step = Step.Paste;
                rpc.Send("nvim_input", "y<C-w>hp");
                break;
            case Step.Paste when state == State.SecondMatch &&
                grid[0][0].Text == "検" && grid[0][2].Text == "索" && grid[0][4].Text == "語":
                step = Step.Delete;
                rpc.Send("nvim_command", """
                    lua assert(vim.api.nvim_get_current_line() == '検索語' and vim.fn.getreg('"') == '検索語')
                    vim.cmd('bdelete ' .. vim.g.pdf_buf)
                    """);
                break;
            case Step.Delete when state == State.Hidden && grid.Layers.Count(w => !w.Floating) == 1:
                step = Step.Invalid;
                rpc.Send("nvim_command", """
                    lua local path = vim.env.NAGI_PDF_FIXTURE .. '.broken.pdf'
                    vim.fn.writefile({'bad data'}, path)
                    local source, bad = vim.api.nvim_get_current_buf()
                    vim.notify = function(message, level)
                      assert(level == vim.log.levels.WARN and message:find('PDF'))
                      assert(not vim.api.nvim_buf_is_valid(bad) and vim.api.nvim_get_current_buf() == source)
                      vim.api.nvim_set_current_line('recovered')
                    end
                    bad = nagi.pdf.open(path)
                    """);
                break;
            case Step.Invalid when state == State.Hidden && grid[0][0].Text == "r" &&
                grid.Layers.Count(w => !w.Floating) == 1:
                step = Step.Done;
                rpc.Send("nvim_command", "qa!");
                break;
        }
    }

    public void Verify()
    {
        if (step != Step.Done) throw new IOException($"Incomplete {Status}");
        Console.WriteLine("GUI passed (PDF cursor, click, search, Visual selection, yank, paste, close, invalid PDF)");
    }
}
