using System.Runtime.InteropServices;
using Nagi.Neovim;

namespace Nagi.IntegrationTests;

sealed class DiagramCheck(bool customTheme)
{
    [DllImport("MacView")] static extern nint currentTexture();
    [DllImport("TextureProbe")] static extern ulong headingRowHash(nint texture, int row);
    [DllImport("TextureProbe")] static extern int headingWidth(nint texture, int row);

    [DllImport("TextureProbe")] static extern int cellPixel(nint texture, int x, int y);
    [DllImport("TextureProbe")] static extern int checkPreviewZoom(int token, int exercise);
    [DllImport("TextureProbe")] static extern void pointerEvent(int action, double col, double row);
    [DllImport("TextureProbe")] static extern int inlineHtmlState(int figure = 0);

    static void Click(double col, double row, bool twice = false)
    {
        pointerEvent(0, col, row);
        pointerEvent(2, col, row);
        if (!twice) return;
        pointerEvent(4, col, row);
        pointerEvent(2, col, row);
    }

    // The first node has a pale explicit fill and inherits the label color.
    static bool HasFill(int rgb)
    {
        for (int x = 0; x < 40; x++)
            if (cellPixel(currentTexture(), x, 3) == rgb) return true;
        return false;
    }

    void CheckSurface(bool dark)
    {
        int expected = customTheme
            ? (dark ? 0x37546a : 0xafe1cb)
            : (dark ? 0x303947 : 0xf6f8fa);
        if (!HasFill(expected)) throw new IOException($"Missing diagram node fill #{expected:x6}");
    }

    enum Step
    {
        Start, Preview, Larger, Smaller, Reset, Zoom, Unmapped, MapClick, TextClick, SingleClick, Recolor, DoubleClick,
        PaleLight, PaleDark, Annotation, Source, Edited, Disabled, Sequence, LightDiagram, DarkDiagram, Fence, EditFence, Light, Restore,
        ChatStreaming, ChatPreview, ChatDisabled, InlinePage, InlineReleased, FigureSnapshot, FigurePage, FigureReleased
    }
    Step step;
    ulong original;
    int token, originalWidth;
    public string Status => step.ToString();

    [DllImport("TextureProbe")] static extern int fencePixel(nint texture, int x, int y, int lower);

    static void CheckEdges(Grid grid, int background)
    {
        var texture = currentTexture();
        foreach (var (row, column, opening) in new[] { (1, 0, true), (4, 30, false), (6, 10, true), (6, 60, true), (8, 0, false) })
        {
            if (grid[row][column].Text != (opening ? "▄" : "▀") ||
                fencePixel(texture, column, row, opening ? 1 : 0) != background ||
                fencePixel(texture, column, row, opening ? 0 : 1) != grid.Background)
                throw new IOException($"Incorrect half-height code edge at {row},{column}");
        }
    }

    static void CheckCode(Grid grid, int row, int keyword, int literal, int bg, int offset)
    {
        if (grid.Colors(grid[row][offset].Style, false).fg != keyword ||
            grid.Colors(grid[row][offset + 11].Style, false).fg != literal ||
            grid.Colors(grid[row + 1][30].Style, false).bg != bg)
            throw new IOException("Unexpected syntax colors or empty line background");
    }

    public bool Advance(Grid grid, Rpc rpc)
    {
        int darkBackground = customTheme ? 0x212332 : 0x161b22;
        const int darkKeyword = 0x93b4ef;
        const int lightKeyword = 0xab87de;
        const int lightString = 0x137455;
        bool preview = grid.Colors(grid[1][0].Style, false).flags >> 8 == 16;
        int currentToken = 0;
        if (preview)
            foreach (var cell in grid[1])
            {
                if (cell.Text is not [>= '0' and <= '9']) break;
                currentToken = currentToken * 10 + cell.Text[0] - '0';
            }
        switch (step)
        {
            case Step.Start:
                step = Step.Preview;
                rpc.Send("nvim_command", """
                    lua vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','~~~mermaid','flowchart LR','A --> B','style A fill:#e3f2fd','~~~','tail'}); vim.api.nvim_win_set_cursor(0,{1,0}); vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Preview when preview:
                CheckSurface(dark: true);
                original = headingRowHash(currentTexture(), 2);
                if (original == headingRowHash(currentTexture(), 1))
                    throw new IOException("Empty diagram");
                if (!HasFill(0xe3f2fd)) throw new IOException("Explicit fill missing on dark background");
                token = currentToken;
                if (cellPixel(currentTexture(), 0, 3) != grid.Background)
                    throw new IOException("Diagram margin covered the editor background");
                originalWidth = headingWidth(currentTexture(), 3);
                step = Step.Larger;
                rpc.Send("nvim_command", """
                    lua
                    local md = nagi.markdown
                    assert(md.media_at_cursor() == nil and md.zoom() == false)
                    for _,row in ipairs({2,6,4}) do
                      vim.api.nvim_win_set_cursor(0,{row,0})
                      assert(md.media_at_cursor() == 'mermaid')
                    end
                    local font, width = nagi.get_font_size(0), md.get_media_size(0)
                    vim.cmd.NagiMarkdownZoom()
                    assert(math.abs(md.get_media_size(0) - width * 1.1) < 1e-6)
                    assert(nagi.get_font_size(0) == font)
                    """);
                break;
            case Step.Larger when preview && grid.Y == 3 && grid[7][0].Text == "t":
                if (checkPreviewZoom(token, 0) != 0 || originalWidth == 0 ||
                    Math.Abs(headingWidth(currentTexture(), 3) - originalWidth * 1.1) > 3)
                    throw new IOException("Diagram did not grow in place by the requested factor");
                step = Step.Smaller;
                rpc.Send("nvim_command", "lua assert(nagi.markdown.zoom(1 / 1.1))");
                break;
            case Step.Smaller when preview && grid[6][0].Text == "t":
                if (grid.Y != 3 || Math.Abs(headingWidth(currentTexture(), 3) - originalWidth) > 1)
                    throw new IOException("Inverse scale did not restore the original diagram size");
                step = Step.Reset;
                rpc.Send("nvim_command", "NagiMarkdownZoom reset");
                break;
            case Step.Reset when preview && grid[1][79].Style == grid[1][0].Style:
                if (currentToken != token || headingRowHash(currentTexture(), 2) != original)
                    throw new IOException("Automatic sizing did not restore the original diagram");
                step = Step.Zoom;
                rpc.Send("nvim_command", """
                    lua
                    vim.o.mouse = 'a'
                    assert(vim.fn.maparg('<LeftMouse>', 'n') == '' and vim.fn.maparg('<2-LeftMouse>', 'n') == '')
                    assert(nagi.markdown.open_overlay())
                    vim.cmd.NagiMarkdownOverlay()
                    -- WebKit's sharper image arrives independently of grid updates.
                    vim.g.zoom_timer = vim.fn.timer_start(40,function()
                      vim.api.nvim_win_set_cursor(0,{4,vim.fn.col('.')==1 and 1 or 0})
                    end,{['repeat']=-1})
                    """);
                break;
            case Step.Zoom:
                int state = checkPreviewZoom(token, 1);
                if (state < 0) throw new IOException($"Invalid diagram zoom: {state}");
                if (state != 2) break;
                if (currentToken != token || headingRowHash(currentTexture(), 2) != original)
                    throw new IOException("Zoom changed the inline diagram");
                step = Step.Unmapped;
                rpc.Send("nvim_command", "call timer_stop(g:zoom_timer)");
                Click(3, 2.5, twice: true);
                break;
            case Step.Unmapped when grid.Y == 2 && grid.X == 8: // Neovim selected "flowchart".
                if (checkPreviewZoom(token, 0) != 0)
                    throw new IOException("Unmapped double click opened the diagram");
                step = Step.MapClick;
                rpc.Send("nvim_input", "<Esc>");
                rpc.Send("nvim_command", """
                    lua
                    vim.keymap.set('n', '<LeftMouse>', function()
                      return nagi.markdown.open_overlay('mouse') and '' or '<LeftMouse>'
                    end, { buffer = true, expr = true })
                    vim.api.nvim_win_set_cursor(0, {4, 0})
                    """);
                break;
            case Step.MapClick when grid.Y == 3 && grid.X == 0:
                // The cursor is on the diagram, but the click is on ordinary text.
                step = Step.TextClick;
                Click(0.5, 0.5);
                break;
            case Step.TextClick when grid.Y == 0 && grid.X == 0:
                if (checkPreviewZoom(token, 0) != 0)
                    throw new IOException("Clicking text opened the diagram under the cursor");
                step = Step.SingleClick;
                Click(4, 2.5);
                rpc.Send("nvim_input", "l"); // Force a redraw after the mapping without leaving the text.
                break;
            case Step.SingleClick when grid.Y == 0 && grid.X == 1:
                if (checkPreviewZoom(token, 0) != 1)
                    throw new IOException("Mapped click did not open the clicked diagram");
                step = Step.Recolor;
                rpc.Send("nvim_command", "highlight Normal guibg=#192a3b | doautocmd ColorScheme");
                break;
            case Step.Recolor when preview && token != currentToken && grid.Background == 0x192a3b:
                if (checkPreviewZoom(token, 0) != 0) throw new IOException("Released preview remained open");
                if (cellPixel(currentTexture(), 0, 3) != 0x192a3b || !HasFill(0xe3f2fd))
                    throw new IOException("Diagram did not follow a same-mode color scheme change");
                token = currentToken;
                step = Step.DoubleClick;
                rpc.Send("nvim_command", """
                    lua
                    vim.keymap.set('n', '<LeftMouse>', '<Nop>', { buffer = true })
                    vim.keymap.set('n', '<2-LeftMouse>', '<Cmd>NagiMarkdownOverlay mouse<CR>', { buffer = true })
                    """);
                Click(5, 2.5, twice: true);
                rpc.Send("nvim_input", "h");
                break;
            case Step.DoubleClick when grid.Y == 0 && grid.X == 0:
                if (checkPreviewZoom(token, 0) != 1)
                    throw new IOException("Mapped double click did not open the clicked diagram");
                step = Step.PaleLight;
                rpc.Send("nvim_command", """
                    lua
                    vim.keymap.del('n', '<LeftMouse>', { buffer = true })
                    vim.keymap.del('n', '<2-LeftMouse>', { buffer = true })
                    vim.cmd('set mouse& background=light')
                    """);
                break;
            case Step.PaleLight when preview && token != currentToken:
                CheckSurface(dark: false);
                if (!HasFill(0xe3f2fd) || cellPixel(currentTexture(), 0, 3) != grid.Background)
                    throw new IOException("Incorrect fill or margin on light background");
                token = currentToken;
                step = Step.PaleDark;
                rpc.Send("nvim_command", "set background=dark");
                break;
            case Step.PaleDark when preview && token != currentToken:
                CheckSurface(dark: true);
                original = headingRowHash(currentTexture(), 2);
                step = Step.Annotation;
                rpc.Send("nvim_command", """
                    lua local ns=vim.api.nvim_create_namespace('test.annotation'); vim.api.nvim_buf_set_extmark(0,ns,2,0,{virt_text={{string.rep('x',100),'Comment'}},virt_text_pos='eol',priority=300}); vim.api.nvim_win_set_cursor(0,{1,1})
                    """);
                break;
            case Step.Annotation when grid.Y == 0 && grid.X == 1:
                if (grid[2][83].Text == "x" || headingRowHash(currentTexture(), 2) != original)
                    throw new IOException("End-of-line annotation obscured or rescaled a diagram row");
                step = Step.Source;
                rpc.Send("nvim_input", "3jA");
                break;
            case Step.Source when grid.Y == 3 && grid[1][0].Text == "~" && grid[3][6].Text == "B":
                if (grid[2][83].Text != "x")
                    throw new IOException("Source view did not restore the annotation");
                rpc.Send("nvim_command", """
                    lua
                    assert(not nagi.markdown.media_at_cursor() and not nagi.markdown.zoom())
                    vim.api.nvim_buf_clear_namespace(0,vim.api.nvim_get_namespaces()['test.annotation'],0,-1)
                    """);
                step = Step.Edited;
                rpc.Send("nvim_input", " --> C<Esc>");
                break;
            case Step.Edited when preview:
                if (original == headingRowHash(currentTexture(), 2))
                    throw new IOException("Diagram did not change after editing");
                step = Step.Disabled;
                rpc.Send("nvim_command", "NagiMarkdown");
                break;
            case Step.Disabled when grid[1][0].Text == "~" && grid[3][12].Text == "C" && grid[6][0].Text == "t":
                step = Step.Sequence;
                rpc.Send("nvim_command", """
                    lua
                    vim.cmd('setlocal wrap linebreak breakindent')
                    vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','~~~mermaid','sequenceDiagram',
                      '%% '..('source '):rep(vim.o.columns), 'participant E as Editor','participant R as Renderer',
                      'E->>R: Markdown','R-->>E: Preview','~~~','tail'})
                    vim.api.nvim_win_set_cursor(0,{1,0})
                    vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Sequence when preview:
                // A two-message sequence should not occupy the full 24-row preview.
                int tail = 1;
                for (; tail <= 18 && grid[tail][0].Text != "t"; tail++)
                    if (grid.Colors(grid[tail][0].Style, false).flags >> 8 != 16)
                        throw new IOException($"Wrapped source interrupted the Mermaid preview at row {tail}");
                if (tail is < 9 or > 18) throw new IOException("Unexpected sequence diagram height");
                original = headingRowHash(currentTexture(), 2);
                token = currentToken;
                step = Step.LightDiagram;
                rpc.Send("nvim_command", "set background=light");
                break;
            case Step.LightDiagram when preview && token != currentToken:
                if (headingRowHash(currentTexture(), 2) == original)
                    throw new IOException("Diagram did not switch to the light theme");
                token = currentToken;
                step = Step.DarkDiagram;
                rpc.Send("nvim_command", "set background=dark");
                break;
            case Step.DarkDiagram when preview && token != currentToken:
                if (headingRowHash(currentTexture(), 2) != original)
                    throw new IOException("Diagram did not restore the dark theme");
                rpc.Send("nvim_command", "NagiMarkdown");
                step = Step.Fence;
                rpc.Send("nvim_command", """
                    lua vim.o.background='dark'; vim.api.nvim_set_hl(0,'@keyword.lua',{fg=0x93b4ef}); vim.api.nvim_set_hl(0,'@string.lua',{fg=0xa5d6ff}); vim.api.nvim_set_hl(0,'@diff.plus.diff',{bg=0x214e35}); vim.api.nvim_set_hl(0,'@diff.minus.diff',{bg=0x492631}); vim.api.nvim_buf_set_lines(0,0,-1,false,{'body','~~~lua','local s = "text"','','~~~','tail','~~~lua:file.lua','local x = 1','~~~','~~~diff lua','-local x = 1','+local x = 2','~~~'}); vim.cmd('NagiMarkdown')
                    """);
                break;
            case Step.Fence when grid[2][2].Text == "l" && grid.Colors(grid[2][0].Style, false).bg == darkBackground:
                CheckEdges(grid, darkBackground);
                CheckCode(grid, 2, darkKeyword, 0xa5d6ff, darkBackground, 2);
                if (grid[1][0].Text == "~" || grid[4][0].Text == "~" || grid[6][1].Text != "f" ||
                    grid.Colors(grid[6][1].Style, false).bg != (customTheme ? 0x36394a : 0x31455c) ||
                    grid.Colors(grid[6][1].Style, false).fg != (customTheme ? 0xab87de : 0xe6edf3) ||
                    grid.Colors(grid[7][2].Style, false).fg != darkKeyword ||
                    grid.Colors(grid[10][3].Style, false).bg != 0x492631 ||
                    grid.Colors(grid[11][3].Style, false).bg != 0x214e35 ||
                    grid.Colors(grid[11][3].Style, false).fg != darkKeyword ||
                    grid.Colors(grid[11][30].Style, false).bg != darkBackground)
                    throw new IOException("Unexpected code label, diff range or language highlighting");
                if (grid.Colors(grid[0][0].Style, false).bg == darkBackground ||
                    grid.Colors(grid[5][0].Style, false).bg == darkBackground)
                    throw new IOException("Code background leaked into prose");
                step = Step.EditFence;
                rpc.Send("nvim_input", "7GI");
                break;
            case Step.EditFence when grid.Y == 6 && grid[6][0].Text == "~":
                rpc.Send("nvim_input", "<Esc>gg");
                step = Step.Light;
                rpc.Send("nvim_command", "lua vim.o.background='light'; vim.api.nvim_set_hl(0,'@keyword.lua',{fg=0xab87de}); vim.api.nvim_set_hl(0,'@string.lua',{fg=0x137455}); vim.api.nvim_set_hl(0,'@diff.plus.diff',{bg=0x123456})");
                break;
            case Step.Light when grid.Colors(grid[2][0].Style, false).bg == 0xf6f8fa:
                CheckEdges(grid, 0xf6f8fa);
                CheckCode(grid, 2, lightKeyword, lightString, 0xf6f8fa, 2);
                if (grid[6][1].Text != "f" || grid.Colors(grid[11][3].Style, false).bg != 0x123456 ||
                    grid.Colors(grid[6][1].Style, false).bg != (customTheme ? 0xafcddd : 0xe1e9f1))
                    throw new IOException("Code preview did not restore in light mode");
                step = Step.Restore;
                rpc.Send("nvim_command", "NagiMarkdown");
                break;
            case Step.Restore when grid[1][0].Text == "~" && grid.Colors(grid[2][0].Style, false).bg != 0xf6f8fa:
                step = Step.ChatStreaming;
                rpc.Send("nvim_command", """
                    lua
                    vim.cmd('bwipeout!')
                    vim.bo.buftype = 'nofile'
                    vim.bo.filetype = 'agentchat'
                    vim.cmd('setlocal wrap linebreak breakindent')
                    vim.api.nvim_buf_set_lines(0,0,-1,false,{'# Agent','```html',
                      '<div title="'..('source '):rep(vim.o.columns)..'" style="background-color:#ff3281;height:64px">Web</div>'})
                    vim.api.nvim_win_set_cursor(0,{1,0})
                    vim.cmd.NagiInline()
                    """);
                break;
            case Step.ChatStreaming when grid[1][0].Text == "`" && grid[2][0].Text == "<":
                step = Step.ChatPreview;
                rpc.Send("nvim_command", """
                    lua
                    vim.api.nvim_buf_set_lines(0,-1,-1,false,{'```','```markdown','# Result','```','Input'})
                    -- The host can conceal both delimiter lines with its own highlighter.
                    vim.treesitter.start(0, 'markdown')
                    vim.bo.modifiable = false
                    """);
                break;
            case Step.ChatPreview when preview:
                if (cellPixel(currentTexture(), 12, 2) != 0xff3281)
                    throw new IOException("Chat HTML did not render its background color");
                // HTML height in cells varies with the font and window width.
                int title = Enumerable.Range(4, 10).FirstOrDefault(row => grid.Colors(grid[row][2].Style, false).flags >> 8 == 1);
                if (grid[0][0].Text != "#" || title == 0 || grid[title][2].Text != "R" ||
                    grid.Colors(grid[title + 1][2].Style, false).flags >> 8 != 9 || headingWidth(currentTexture(), title) == 0)
                    throw new IOException("Fenced chat heading did not render independently of the speaker label");
                step = Step.ChatDisabled;
                rpc.Send("nvim_command", "setlocal nowrap | NagiInline");
                break;
            case Step.ChatDisabled when grid[1][0].Text == "`" && grid[2][0].Text == "<" && grid[5][0].Text == "#" && grid[7][0].Text == "I":
                if (cellPixel(currentTexture(), 12, 2) == 0xff3281)
                    throw new IOException("Chat HTML pixels remained after disabling inline preview");
                step = Step.InlinePage;
                rpc.Send("nvim_command", """
                    lua
                    vim.bo.modifiable = true
                    vim.api.nvim_buf_set_lines(0,0,-1,false,{'# Agent','```html',
                      '<div style="height:1800px;background:cyan" onclick="document.title=1">' ..
                      '<div data-bar="n" style="height:100px;background:red"></div><a href="#target">Native preview</a>' ..
                      '<input type="range" id="n" value="30" oninput="document.title=4"><input type="file">' ..
                      '<output for="n" data-factor="2"></output>' ..
                      '<script>document.title=2</script><img src="data:," onerror="document.title=3"></div>', '```'})
                    vim.bo.modifiable = false
                    vim.cmd.NagiInline()
                    -- WebKit can load and scroll without triggering an editor redraw.
                    vim.b.inline_timer = vim.fn.timer_start(40, function()
                      vim.api.nvim_win_set_cursor(0, {vim.fn.line('.'), vim.fn.col('.') == 1 and 3 or 0})
                    end, {['repeat']=-1})
                    """);
                break;
            case Step.InlinePage when preview:
                if (cellPixel(currentTexture(), 4, 2) != 0xff0000 || cellPixel(currentTexture(), 20, 2) != 0x00ffff)
                    throw new IOException("The grid snapshot did not apply the slider's initial bar width");
                int htmlState = inlineHtmlState();
                if (htmlState < 0) throw new IOException($"Invalid inline HTML view: {htmlState}");
                if (htmlState != 2) break;
                step = Step.InlineReleased;
                rpc.Send("nvim_command", "NagiInline");
                break;
            case Step.InlineReleased when grid[1][0].Text == "`" && grid[2][0].Text == "<" && inlineHtmlState() == 0:
                step = Step.FigureSnapshot;
                rpc.Send("nvim_command", """
                    lua
                    local api, preview = vim.api, require('nagi.preview')
                    vim.o.mouse = 'a'
                    vim.bo.modifiable = true
                    api.nvim_buf_set_lines(0, 0, -1, false, {'Figure  Demo  gF open', '', 'Tail'})
                    vim.bo.modifiable = false
                    local view = { buf = api.nvim_get_current_buf(), tab = api.nvim_get_current_tabpage(),
                      media = api.nvim_create_namespace('chat.figure'), width = api.nvim_win_get_width(0) }
                    local item = { kind = 'image', dark = false, bg = 0, view = view, first = 1, last = 1,
                      columns = view.width, source = vim.fs.dirname(vim.env.NAGI_WEB_FIXTURE)..'/figure.svg' }
                    view.blocks, nagi.test_figure = { item }, item
                    preview.enqueue(item, function() require('nagi.markdown.media').display(view) end)
                    preview.pump()
                    """);
                break;
            case Step.FigureSnapshot when preview:
                if (cellPixel(currentTexture(), 12, 3) != 0xff0000 || inlineHtmlState() != 0)
                    throw new IOException("Expected the figure snapshot before the document arrived");
                token = currentToken;
                step = Step.FigurePage;
                rpc.Send("nvim_command", """
                    lua
                    local html = [[<!doctype html><html><head><style>
                      html, body { margin: 0; background: cyan }
                      input { position: absolute; left: 10%; width: 80%; top: 50%; margin: -16px 0 0; height: 32px }
                      [data-bar] { background: blue; height: 8px }
                    </style></head><body>
                      <input type="range" id="x" min="0" max="100" value="50">
                      <output for="x" data-factor="2"></output><div data-bar="x"></div>
                    </body></html>]]
                    local attach = require('nagi.preview').attach_html
                    assert(not attach(nagi.test_figure, string.rep('x', 160 * 1024 + 1), 920))
                    assert(attach(nagi.test_figure, html, 920))
                    assert(not attach(nagi.test_figure, html, 920))
                    """);
                break;
            case Step.FigurePage:
                if (grid.Y != 0 || currentToken != token || cellPixel(currentTexture(), 12, 3) != 0xff0000)
                    throw new IOException("Interacting with a figure moved the cursor or cleared its snapshot");
                int figureState = inlineHtmlState(1);
                if (figureState < 0) throw new IOException($"Invalid live figure: {figureState}");
                if (figureState != 2) break;
                step = Step.FigureReleased;
                rpc.Send("nvim_command", """
                    lua
                    local item = nagi.test_figure
                    require('nagi.preview').release(item)
                    assert(not require('nagi.preview').attach_html(item, '<div>Late</div>', 920))
                    vim.api.nvim_buf_clear_namespace(0, item.view.media, 0, -1)
                    nagi.test_figure = nil
                    """);
                break;
            case Step.FigureReleased when !preview && inlineHtmlState(1) == 0:
                rpc.Send("nvim_command", "call timer_stop(b:inline_timer) | set mouse&");
                return true;
        }
        return false;
    }
}
