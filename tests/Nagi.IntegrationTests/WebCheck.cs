using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class WebCheck(bool persistent)
{
    enum Step { Open, Reload, Navigate, Back, Forward, End, Hidden, Restored, Closed }
    enum State { Hidden, Loading, Ready, Reloaded, Second, First, NoClick }

    [DllImport("TextureProbe")] static extern State webState(int persistent);
    [DllImport("TextureProbe")] static extern void webClick(int button);

    Step step;
    public string Status => step.ToString();

    public void Open(Rpc rpc)
    {
        rpc.Send("nvim_command", """
            lua assert(not pcall(nagi.web.open,'javascript:alert(1)'))
            assert(not pcall(nagi.web.reload))
            local buf = nagi.web.open(vim.env.NAGI_WEB_FIXTURE)
            assert(buf == vim.api.nvim_get_current_buf() and vim.bo[buf].filetype == 'nagiweb')
            for _, key in ipairs({'i','r','R','H','L','q'}) do
              assert(vim.fn.maparg(key,'n',false,true).buffer ~= 1, key)
            end
            -- Loading WebKit documents does not invalidate the editor grid.
            vim.g.web_timer = vim.fn.timer_start(40, function()
              if vim.api.nvim_get_current_buf() == buf then
                vim.api.nvim_win_set_cursor(0, { 1, vim.fn.col('.') == 1 and 3 or 0 })
              end
            end, {['repeat']=-1})
            """);
    }

    public bool Advance(Grid grid, Rpc rpc)
    {
        var state = webState(persistent ? 1 : 0);
        if ((int)state < 0) throw new IOException($"Invalid web view at {step}: {state}");
        switch (step)
        {
            case Step.Open when state == State.Ready:
                step = Step.Reload;
                File.WriteAllText(Environment.GetEnvironmentVariable("NAGI_WEB_FIXTURE")!, """
                    <title>Web reloaded</title>
                    <button style="position:fixed;inset:0">Click target</button>
                    <script>
                      document.addEventListener('click', () => {
                        location.hash = 'second';
                        for (const type of ['mousedown', 'mouseup', 'click', 'auxclick'])
                          document.addEventListener(type, () => document.title = 'Unexpected click');
                      }, {once: true});
                    </script>
                    """);
                rpc.Send("nvim_command", "lua nagi.web.reload()");
                break;
            case Step.Reload when state == State.Reloaded:
                step = Step.Navigate;
                webClick(0); // A normal left click must reach the page.
                break;
            case Step.Navigate when state == State.Second:
                step = Step.Back;
                webClick(3);
                break;
            case Step.Back when state == State.First:
                step = Step.Forward;
                webClick(4);
                break;
            case Step.Forward when state == State.Second:
                step = Step.End;
                webClick(4); // No forward entry remains. Must not click the page.
                break;
            case Step.End when state == State.NoClick:
                step = Step.Hidden;
                rpc.Send("nvim_command", "bprevious");
                break;
            case Step.Hidden when state == State.Hidden:
                step = Step.Restored;
                rpc.Send("nvim_command", "bnext");
                break;
            case Step.Restored when state == State.NoClick:
                step = Step.Closed;
                rpc.Send("nvim_command", "bdelete");
                break;
            case Step.Closed when state == State.Hidden && grid.Layers.Count(layer => !layer.Floating && layer.Window > 0) == 1:
                rpc.Send("nvim_command", "call timer_stop(g:web_timer)");
                return true;
        }
        return false;
    }
}
