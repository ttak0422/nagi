using System.Runtime.InteropServices;
using MessagePack;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class ArrowCheck : IGuiCheck
{
    [DllImport("TextureProbe")]
    static extern int checkArrows(int lines, int labels, [MarshalAs(UnmanagedType.LPUTF8Str)] string text, int color,
        out double centerY);

    internal static double Check(int lines, int labels, string text = "", int color = 0)
    {
        if (checkArrows(lines, labels, text, color, out double center) == 0)
            throw new IOException($"Expected {lines} arrows and {labels} labels including '{text}'");
        return center;
    }

    const string Label = "① send_to_claude\n依頼を渡す";
    const int Blue = 0x72caff;
    enum Step { Start, Shown, Edited, Hidden, Restored, Replaced, Cleared, Done }
    Step step;
    double origin;
    public string Status => $"Arrows {step}";

    // Neovim sends no grid_line if an identical marker is removed and
    // replaced before the next redraw. Replay just those two notifications.
    static void CheckUnchangedGrid(Grid grid)
    {
        var events = new UiEvents(grid, false);
        void Notify(string arrows)
        {
            var reader = new MessagePackReader(MessagePackSerializer.ConvertFromJson(
                $$"""["nagi_arrows",[{{arrows}}]]"""));
            try
            {
                reader.ReadArrayHeader();
                events.Notify(ref reader);
            }
            finally { reader.Dispose(); }
        }
        int slot = grid.Layers.SelectMany(layer => layer.Anchors ?? []).First().Slot;
        Notify("[]");
        Check(0, 0);
        Notify($$"""[[[],[1,{{slot}},0],{{Blue}},"再表示"]]""");
        Check(1, 1, "再表示", Blue);
    }

    public void Advance(Grid grid, Rpc rpc)
    {
        // The first cell in the left split identifies the committed redraw.
        switch (step)
        {
            case Step.Start:
                step = Step.Shown;
                rpc.Send("nvim_command", """
                    lua local a = vim.api
                    vim.cmd('set hidden nonumber signcolumn=no nowrap scrolloff=0')
                    local left = a.nvim_get_current_buf()
                    local right = a.nvim_create_buf(false,true)
                    local words = vim.fn['repeat']({''},23)
                    words[1], words[5], words[18], words[23] = 'A', 'source', 'hello world', 'ABC      XYZ'
                    a.nvim_buf_set_lines(left,0,-1,false,words)
                    local rows = vim.fn['repeat']({''},40)
                    rows[11] = '\t日本語 target'
                    a.nvim_buf_set_lines(right,0,-1,false,rows)
                    local win = a.nvim_open_win(right,false,{split='right'})
                    _G.fixture = {left=left, right=right, win=win}
                    local tick = a.nvim_buf_get_changedtick(right)
                    local src = {buf=left, range={4,0,4,6}}
                    local dest = {buf=right, range={10,1,10,10}}
                    local edge = {from='source', to=dest, label='① send_to_claude\n依頼を渡す', color='#72caff'}
                    nagi.mark.add('日本語',{buf=right})
                    nagi.annotations.replace('flow',{ranges={source=src},arrows={edge,{to='source'}}})
                    nagi.annotations.replace('note',{arrows={
                      {from={range={17,0,17,5}},to={range={17,6,17,11}},label='隣の単語'},
                      {from={range={22,0,22,3}},to={range={22,9,22,12}},label='短い線より長い説明'},
                    }})
                    local function reject(bad)
                      assert(not pcall(nagi.annotations.replace,'flow',{arrows={{to=src},bad}}))
                    end
                    reject({to=src,label=42})
                    reject({to=src,label='invalid\tlabel'})
                    reject({to=src,color='invalid color'})
                    reject({to={buf=right,range={10,2,10,10}}})
                    assert(a.nvim_buf_get_changedtick(right)==tick)
                    local ns=a.nvim_get_namespaces()['nagi.annotations']
                    assert(#a.nvim_buf_get_extmarks(left,ns,0,-1,{})==6)
                    function fixture.signal(c) a.nvim_buf_set_lines(left,0,1,false,{c}) end
                    """);
                break;
            case Step.Shown when grid[0][0].Text == "A":
                origin = Check(4, 3, Label, Blue);
                step = Step.Edited;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_set_lines(fixture.right,4,4,false,{'','',''})
                    fixture.signal('B')
                    """);
                break;
            case Step.Edited when grid[0][0].Text == "B":
                if (Check(4, 3, Label, Blue) >= origin) throw new IOException("Arrow label did not follow the edit");
                step = Step.Hidden;
                rpc.Send("nvim_command", """
                    lua local a = vim.api
                    local copy = a.nvim_create_buf(false,true)
                    a.nvim_buf_set_lines(copy,0,-1,false,a.nvim_buf_get_lines(fixture.right,0,-1,false))
                    a.nvim_win_set_buf(fixture.win,copy)
                    fixture.signal('C')
                    """);
                break;
            case Step.Hidden when grid[0][0].Text == "C":
                Check(3, 2);
                step = Step.Restored;
                rpc.Send("nvim_command", "lua vim.api.nvim_win_set_buf(fixture.win,fixture.right); fixture.signal('D')");
                break;
            case Step.Restored when grid[0][0].Text == "D":
                Check(4, 3, Label, Blue);
                step = Step.Replaced;
                rpc.Send("nvim_command", """
                    lua nagi.annotations.replace('flow',{arrows={{to={range={4,0,4,6}},label='変更後',color=0xffbb57}}})
                    nagi.annotations.clear('note')
                    nagi.annotations.clear('note')
                    fixture.signal('E')
                    """);
                break;
            case Step.Replaced when grid[0][0].Text == "E":
                Check(1, 1, "変更後", 0xffbb57);
                CheckUnchangedGrid(grid);
                step = Step.Cleared;
                rpc.Send("nvim_command", """
                    lua nagi.annotations.replace('flow',{arrows={}})
                    local ns=vim.api.nvim_get_namespaces()['nagi.annotations']
                    for _,buf in ipairs({fixture.left,fixture.right}) do
                      assert(#vim.api.nvim_buf_get_extmarks(buf,ns,0,-1,{})==0)
                    end
                    fixture.signal('F')
                    """);
                break;
            case Step.Cleared when grid[0][0].Text == "F":
                Check(0, 0);
                step = Step.Done;
                rpc.Send("nvim_command", "qa!");
                break;
        }
    }

    public void Verify()
    {
        if (step != Step.Done) throw new IOException($"Incomplete {Status}");
    }
}
