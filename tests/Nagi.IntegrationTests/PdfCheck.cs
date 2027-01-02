using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class PdfCheck : IGuiCheck
{
    [DllImport("TextureProbe")] static extern int writePdfFixture();
    [DllImport("TextureProbe")] static extern State pdfState();
    [DllImport("TextureProbe")] static extern void pdfClickSecondLine();
    [DllImport("TextureProbe")] static extern int pdfZoomMatches(double zoom, int bars);
    [DllImport("TextureProbe")] static extern void pdfWheel();
    [DllImport("TextureProbe")] static extern int pdfGestures();

    enum State { Hidden, Loading, FirstLine, SecondLine, FirstMatch, SecondMatch, Selected, NoCursor, FirstMatchOnly, SecondMatchOnly, PrefixSelected }
    enum Step { Open, Ready, ShowCursor, Wheel, Zoom, Bars, HiddenBars, Shrink, Fit, Down, Caption, Up, Click, Search, HideCursor, Next,
        BlockRight, BlockLeft, BlockYank, Visual, Paste, Delete, Invalid, Done }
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
                    assert(nagi.g.pdf_scrollbars == false and nagi.g.pdf_cursor == false)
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
            case Step.Ready when state == State.NoCursor &&
                grid.Layers.Any(w => w.Id == grid.CursorGrid && w.Left > 0 && w.Height > 1 && w[1][0].Text == "B"):
                if (pdfZoomMatches(1, 0) == 0) throw new IOException("PDF did not open fitted with hidden scrollbars");
                step = Step.ShowCursor;
                rpc.Send("nvim_command", "lua nagi.g.pdf_cursor = true");
                break;
            case Step.ShowCursor when state == State.FirstLine:
                step = Step.Wheel;
                pdfWheel();
                break;
            case Step.Wheel:
                int gestures = pdfGestures();
                if (gestures < 0) throw new IOException($"Failed PDF gesture check {gestures}");
                if (gestures == 0) break;
                step = Step.Zoom;
                rpc.Send("nvim_command", """
                    lua assert(vim.fn.line('.') == 1, 'PDF drag moved the cursor')
                    vim.cmd('NagiPdfZoom reset')
                    assert(nagi.pdf.zoom(2))
                    """);
                break;
            case Step.Zoom when pdfZoomMatches(2, 0) != 0:
                step = Step.Bars;
                rpc.Send("nvim_command", "lua nagi.g.pdf_scrollbars = true");
                break;
            case Step.Bars when pdfZoomMatches(2, 1) != 0:
                step = Step.HiddenBars;
                rpc.Send("nvim_command", "lua nagi.g.pdf_scrollbars = nil");
                break;
            case Step.HiddenBars when pdfZoomMatches(2, 0) != 0:
                step = Step.Shrink;
                rpc.Send("nvim_command", "NagiPdfZoom 0.75");
                break;
            case Step.Shrink when pdfZoomMatches(1.5, 0) != 0:
                step = Step.Fit;
                rpc.Send("nvim_command", "NagiPdfZoom reset");
                break;
            case Step.Fit when pdfZoomMatches(1, 0) != 0:
                step = Step.Down;
                rpc.Send("nvim_input", "j");
                break;
            case Step.Down when state == State.SecondLine:
                // Resolve a new range after PDFKit has laid out, scrolled and
                // zoomed the document, without relying on a cached selection.
                step = Step.Caption;
                rpc.Send("nvim_command", """
                    lua nagi.annotations.replace('page',{arrows={{
                      to={kind='pdf',range={1,0,1,4}},label='Beta の説明',color='#ffbb57',
                    }}})
                    """);
                break;
            case Step.Caption when grid.Arrows.Active:
                ArrowCheck.Check(1, 1, "Beta の説明", 0xffbb57);
                step = Step.Up;
                rpc.Send("nvim_command", "lua nagi.annotations.clear('page')");
                rpc.Send("nvim_input", "k");
                break;
            case Step.Up when state == State.FirstLine:
                ArrowCheck.Check(0, 0);
                step = Step.Click;
                pdfClickSecondLine();
                break;
            case Step.Click when state == State.SecondLine:
                step = Step.Search;
                rpc.Send("nvim_input", "/検索語<CR>");
                break;
            case Step.Search when state == State.FirstMatch:
                step = Step.HideCursor;
                rpc.Send("nvim_command", "lua nagi.g.pdf_cursor = nil");
                break;
            case Step.HideCursor when state == State.FirstMatchOnly:
                step = Step.Next;
                rpc.Send("nvim_input", "n");
                break;
            case Step.Next when state == State.SecondMatchOnly:
                step = Step.BlockRight;
                rpc.Send("nvim_input", "<C-v>l");
                break;
            case Step.BlockRight when state == State.PrefixSelected:
                step = Step.BlockLeft;
                rpc.Send("nvim_input", "<Esc>l<C-v>2h");
                break;
            case Step.BlockLeft when state == State.Selected:
                step = Step.BlockYank;
                rpc.Send("nvim_input", "y");
                break;
            case Step.BlockYank when state == State.SecondMatchOnly:
                step = Step.Visual;
                rpc.Send("nvim_command", """
                    lua assert(vim.fn.getreg('"') == '検索語' and vim.fn.getregtype('"'):byte() == 22)
                    -- From the final character, iw changes only the Visual anchor.
                    vim.cmd('normal! 2lviw')
                    """);
                break;
            case Step.Visual when state == State.Selected:
                step = Step.Paste;
                rpc.Send("nvim_command", "lua nagi.g.pdf_cursor = true");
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
        Console.WriteLine("GUI passed (PDF scrollbars, wheel, pan, zoom, cursor, click, search, Visual and block selection, yank, paste, close, invalid PDF)");
    }
}
