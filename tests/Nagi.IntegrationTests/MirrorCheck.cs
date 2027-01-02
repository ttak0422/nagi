using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class MirrorCheck : IGuiCheck
{
    [DllImport("TextureProbe")] static extern int mirrorState(int start);

    enum Step { Open, Choose, Capture, Detach, Restore, Close, Done }
    Step step;
    public string Status => $"mirror {step}";

    public void Advance(Grid grid, Rpc rpc)
    {
        if (step == Step.Open)
        {
            step = Step.Choose;
            rpc.Send("nvim_command", """
                lua local api = vim.api
                assert(not pcall(nagi.web.mirror, 'https://example.org'))
                local buf = nagi.web.mirror()
                assert(vim.bo[buf].filetype == 'nagimirror' and vim.bo[buf].bufhidden == 'wipe')
                assert(not vim.rpcrequest(1, 'nagi_mirror_open', 999999, ''))
                vim.cmd('wincmd h')
                vim.cmd.NagiMirror()
                assert(api.nvim_get_current_buf() == buf and #api.nvim_list_wins() == 2)
                vim.g.mirror_buf = buf
                vim.g.mirror_timer = vim.fn.timer_start(40, function() vim.o.ruler = not vim.o.ruler end, {['repeat']=-1})
                """);
            return;
        }

        int state = mirrorState(step == Step.Choose ? 1 : 0);
        if (state < 0) throw new IOException($"Invalid {Status}: {state}");
        switch (step)
        {
            case Step.Choose when state == 1:
                step = Step.Capture;
                break;
            case Step.Choose when state == 2:
            case Step.Capture when state == 2:
                step = Step.Detach;
                rpc.Send("nvim_command", "tabnew");
                break;
            case Step.Detach when state == 0:
                step = Step.Restore;
                rpc.Send("nvim_command", "NagiMirror");
                break;
            case Step.Restore when state == 1:
                step = Step.Close;
                rpc.Send("nvim_command", "close");
                break;
            case Step.Close when state == 0:
                step = Step.Done;
                rpc.Send("nvim_command", """
                    lua vim.fn.timer_stop(vim.g.mirror_timer)
                    assert(not vim.api.nvim_buf_is_valid(vim.g.mirror_buf))
                    vim.cmd('qa!')
                    """);
                break;
        }
    }

    public void Verify()
    {
        if (step != Step.Done) throw new IOException($"Incomplete {Status}");
    }
}
