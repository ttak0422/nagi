using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class MediaCheck : IGuiCheck
{
    [DllImport("TextureProbe")] static extern int writePdfFixture();
    [DllImport("TextureProbe")] static extern Views mediaState(out nint frame);

    [Flags] enum Views { None = 0, Pdf = 1, Image = 2, Loading = 4, Animation = 8 }
    enum Step { Open, Pdf, Split, Labeled, Tab, Restore, Close, Gif, Between, Webp, Done }
    Step step;
    Views views;
    nint firstFrame;
    public string Status => $"Media {step}, native views {views}, first frame seen {firstFrame != 0}";

    public void Advance(Grid grid, Rpc rpc)
    {
        views = mediaState(out var frame);
        if ((int)views < 0) throw new IOException($"Invalid {Status}");
        switch (step)
        {
            case Step.Open:
                if (writePdfFixture() == 0) throw new IOException("Could not create PDF fixture");
                step = Step.Pdf;
                rpc.Send("nvim_command", """
                    lua local api, path = vim.api, vim.env.NAGI_PDF_FIXTURE
                    local win = api.nvim_get_current_win()
                    local defaults = nagi.g.media_file_patterns
                    for _,ext in ipairs({'pdf','png','jpg','jpeg','gif','webp'}) do
                      assert(vim.tbl_contains(defaults, '*.' .. ext))
                    end
                    assert(not pcall(function() nagi.g.media_file_patterns = {'*.pdf', '*'} end))
                    assert(vim.deep_equal(nagi.g.media_file_patterns, defaults))
                    local function plain(suffix)
                      local name = path .. suffix
                      vim.fn.writefile({'ordinary'}, name)
                      vim.cmd('edit ' .. vim.fn.fnameescape(name))
                      assert(vim.bo.modifiable and api.nvim_get_current_line() == 'ordinary')
                    end
                    plain('.txt')
                    vim.cmd('edit ' .. vim.fn.fnameescape(path .. '.new.pdf'))
                    assert(vim.bo.buftype == '' and vim.bo.modifiable and vim.bo.filetype == 'pdf')
                    nagi.g.media_file_patterns = {}
                    plain('.disabled.pdf')
                    local only_pdf = {'*.pdf'}
                    nagi.g.media_file_patterns = only_pdf
                    only_pdf[1] = '*.png'
                    nagi.g.media_file_patterns[1] = '*.gif'
                    assert(nagi.g.media_file_patterns[1] == '*.pdf')
                    vim.cmd('edit!')
                    assert(vim.bo.filetype == 'nagipdf')
                    nagi.g.media_file_patterns = {}
                    vim.cmd('edit!')
                    assert(vim.bo.modifiable and not vim.bo.readonly and vim.bo.buftype == '')
                    assert(api.nvim_get_current_line() == 'ordinary')
                    nagi.g.media_file_patterns = {'*.pdf'}
                    plain('.excluded.png')
                    nagi.g.media_file_patterns = nil
                    assert(vim.deep_equal(nagi.g.media_file_patterns, defaults))
                    vim.cmd('edit ' .. vim.fn.fnameescape(path))
                    vim.cmd('edit!')
                    assert(api.nvim_get_current_win() == win and #api.nvim_list_wins() == 1)
                    -- Keep presenting frames while the native decoders complete.
                    local tick = 0
                    vim.fn.timer_start(40, function()
                      tick = tick + 1
                      vim.wo.statusline = tostring(tick)
                    end, {['repeat']=-1})
                    """);
                break;
            case Step.Pdf when views == Views.Pdf && grid[0][0].Text == "A" && grid[1][0].Text == "B":
                step = Step.Split;
                rpc.Send("nvim_command", """
                    lua local path = vim.env.NAGI_PDF_FIXTURE
                    assert(vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)) == vim.uv.fs_realpath(path), 'lost PDF path')
                    assert(vim.bo.filetype == 'nagipdf', vim.bo.filetype)
                    vim.bo.buflisted = false
                    assert(vim.bo.readonly and not vim.bo.modifiable and not pcall(vim.cmd, 'write!'))
                    vim.bo.buflisted = true
                    vim.cmd('vsplit ' .. vim.fn.fnameescape(path .. '.PNG'))
                    """);
                break;
            case Step.Split when views == (Views.Pdf | Views.Image):
                step = Step.Labeled;
                rpc.Send("nvim_command", """
                    lua local path = vim.env.NAGI_PDF_FIXTURE .. '.PNG'
                    assert(#vim.api.nvim_list_wins() == 2)
                    assert(vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)) == vim.uv.fs_realpath(path), 'lost image path')
                    assert(vim.bo.filetype == 'nagiimage' and vim.bo.readonly and not vim.bo.modifiable)
                    assert(not pcall(vim.cmd, 'write!'))
                    local pdf = vim.fn.bufnr(vim.env.NAGI_PDF_FIXTURE)
                    local line = vim.api.nvim_buf_get_lines(pdf,2,3,false)[1]
                    local first,last = line:find('検索語',1,true)
                    nagi.annotations.replace('media',{arrows={{
                      from={kind='image',buf=0,u=.5,v=.5},
                      to={kind='pdf',buf=pdf,range={2,first-1,2,last}},
                      label='資料の参照先',color='#ffbb57',
                    }}})
                    """);
                break;
            case Step.Labeled when grid.Arrows.Active:
                ArrowCheck.Check(1, 1, "資料の参照先", 0xffbb57);
                step = Step.Tab;
                rpc.Send("nvim_command", "lua vim.cmd('tabedit ' .. vim.fn.fnameescape(vim.env.NAGI_PDF_FIXTURE .. '.PNG'))");
                break;
            case Step.Tab when views == Views.Image:
                ArrowCheck.Check(0, 0);
                step = Step.Restore;
                rpc.Send("nvim_command", """
                    lua assert(#vim.api.nvim_list_tabpages() == 2 and vim.bo.filetype == 'nagiimage')
                    vim.cmd.tabclose()
                    """);
                break;
            case Step.Restore when views == (Views.Pdf | Views.Image):
                ArrowCheck.Check(1, 1, "資料の参照先", 0xffbb57);
                step = Step.Close;
                rpc.Send("nvim_command", """
                    lua vim.cmd.only()
                    vim.cmd('edit ' .. vim.fn.fnameescape(vim.env.NAGI_PDF_FIXTURE .. '.txt'))
                    """);
                break;
            case Step.Close when views == Views.None && grid[0][0].Text == "o":
                ArrowCheck.Check(0, 0);
                step = Step.Gif;
                rpc.Send("nvim_command", "lua nagi.annotations.clear('media'); vim.cmd('edit ~/two.gif')");
                break;
            case Step.Gif or Step.Webp when views == Views.Animation:
                if (firstFrame == 0) firstFrame = frame;
                if (firstFrame == frame) break;
                if (step == Step.Gif)
                {
                    // Wait for the old view to disappear so its last frame
                    // cannot be counted toward the next decoder's result.
                    step = Step.Between;
                    rpc.Send("nvim_command", "enew");
                }
                else
                {
                    step = Step.Done;
                    rpc.Send("nvim_command", "qa!");
                }
                break;
            case Step.Between when views == Views.None:
                firstFrame = 0;
                step = Step.Webp;
                rpc.Send("nvim_command", "edit ~/two.webp");
                break;
        }
    }

    public void Verify()
    {
        if (step != Step.Done) throw new IOException($"Incomplete {Status}");
        Console.WriteLine("GUI passed (media auto-open, patterns, write protection, splits, tabs, GIF and WebP playback)");
    }
}
