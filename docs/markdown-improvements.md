# Preview Markdown in Nagi

Open a Markdown file and run `:NagiMarkdown` to turn the preview on or off.

## Preview code blocks in a chat

Run `:NagiInline` in a Neovim chat buffer to preview fenced blocks. Run it again to return to the source.
The command works in read-only and `nofile` buffers. It keeps the buffer's text, filetype, mappings and Tree-sitter highlighter.
Nagi temporarily adjusts the window's conceal options and restores them when you turn the preview off.
Use Neovim 0.13 with the Markdown and Markdown inline parsers. Terminal buffers are unsupported.

Both `:NagiInline` and `:NagiMarkdown` recognize these fence labels, using backticks or tildes.

| Label | Preview |
| --- | --- |
| `markdown`, `md` | Headings, lists, tables, emphasis and nested media blocks |
| `mermaid` | Diagram |
| `math` | Display equation |
| `svg` | Static image |
| `html` | Selectable WebKit content, native controls and a subset of inline CSS |

Nagi waits for the closing fence, so a partial reply stays readable during streaming.
Ordinary text follows the window's `wrap` setting. Once a media preview appears, wrapped source lines stay hidden until you edit or select the block.
Raw HTML outside a labeled block stays as text. Inline mode skips Markdown image requests to local files and URLs.
Media blocks are limited to 128 lines including the fences and 32 KiB of content. A failed preview leaves the source visible.

To enable fence detection automatically, replace `agentchat` with your plugin's filetype (see `:setlocal filetype?`).

```lua
if vim.g.nagi then
  vim.api.nvim_create_autocmd('FileType', {
    pattern = 'agentchat',
    callback = function(ev) nagi.render(ev.buf) end,
  })
end
```

### Read an inline HTML preview

Nagi displays `html` blocks and HTML ranges directly in a WKWebView. The page uses the available text width up to 1024 points, even with `nowrap`. Tall content can scroll inside the preview without shrinking the text.

- Scroll over an unfocused preview to move through the conversation.
- Click inside the preview to scroll its contents or drag to select text. Use Command-C to copy the selection.
- Press Escape or click outside to return to Neovim. Control-W returns to Neovim and starts a window command.

HTML blocks support disclosure sections (`details` and `summary`), checkboxes, radio buttons and sliders. Drag the slider in this example to update the number and the width of the blue bar. The output multiplies the slider value by `data-factor`, which defaults to 1.

```html
<label for="progress">Progress</label>
<input type="range" id="progress" min="0" max="100" value="40">
<output for="progress" data-factor="2"></output>
<div data-bar="progress" style="height:8px;background:#2781da"></div>
```

Nagi rebuilds fenced HTML from supported elements and inline styles. The preview uses a nonpersistent data store and ignores scripts, event handlers, external resources, stylesheets and link targets. Use `:NagiWeb` to open a website that needs JavaScript or network access.

Chat plugins can also supply a checked, self-contained HTML document for a figure. Once the PNG has loaded, call `require('nagi.preview').attach_html(item, html, width)` with the same image item and the original layout width in CSS pixels. Nagi fits the page to the image, including the document's CSS and inline SVG. The PNG stays available if the page fails to load. Releasing the item also closes the page.

Up to four previews use live views at a time. Nagi keeps an image for additional blocks, while a page loads, during smooth scrolling, when a floating window overlaps a preview and in CRT mode. `:NagiMarkdownOverlay` opens the image for closer inspection.

### Limit previews to assistant replies

Whole-buffer detection includes matching examples in prompts and tool output.
Select the lines of a reply and run `:'<,'>NagiInline` to scan only those lines.
Use `:'<,'>NagiInline markdown` to render a reply that has no outer fence.
You can also give a line range and one of the other labels, such as `:12,16NagiInline mermaid`.

Plugins can call `nagi.render` after updating the buffer. Pass one range or an ordered list of non-overlapping ranges.
Each call replaces the previous set. Rows start at zero and exclude `end_row`.

```lua
nagi.render(0, {
  { start_row = 2, end_row = 8, filetype = 'markdown' },
  { start_row = 12, end_row = 20, filetype = 'fences' },
})
```

Here the first reply is Markdown throughout. Only closed, labeled blocks in the second reply get previews.
Nagi tracks each range as earlier lines move. Pass updated ranges when appending to a reply, replacing its boundary lines or regenerating the conversation.
Use `nagi.render(0, {})` to clear the previews. Buffer `0` means the current buffer.

## Move through wrapped table rows

Nagi leaves navigation keys unmapped.
Add the following code to Neovim's `after/ftplugin/markdown.lua` to move up and down within table cells.
The example preserves existing mappings and handles both automatic line wrapping and explicit `<br>` breaks.

```lua
if not vim.g.nagi then return end

for key, direction in pairs({ j = 'down', k = 'up', gj = 'down', gk = 'up' }) do
  if vim.fn.mapcheck(key, 'n') == '' then
    vim.keymap.set('n', key, function()
      return nagi.markdown.scroll_key(direction, #key == 2) or key
    end, { buffer = true, expr = true, silent = true })
  end
end
```

In ordinary text, `j` and `k` move by buffer line, while `gj` and `gk` move by screen line.
Neovim handles counts such as `2j`.

If you already map `j` to `gj`, return `nagi.markdown.scroll_key('down') or 'gj'` from your existing expression mapping.
For upward motion, return `nagi.markdown.scroll_key('up') or 'gk'`.

## Edit and select text

- In Insert and Replace modes, Nagi shows the Markdown source on the cursor line. The preview returns as soon as you switch back to Normal mode.
- In Visual mode, the cursor line shows the source for characterwise, linewise, and blockwise selections. When you move the cursor to another line, the previous line returns to preview even if it stays selected.
- When you edit or select text in a table, Nagi stops drawing borders and aligning columns for the entire table. You can see the Markdown source in every cell, including `**` markers and link destinations.
- The preview renders `- **bold**` as • **bold**. Tabs after list markers, checkboxes, and blockquote markers keep their original tab stops.

## Show the file's last modification time

Load the [timestamp example](../scripts/markdown-updated.lua) to display a label at the end of the first line of a saved Markdown file.
The label shows the Japanese word for "Updated" followed by a local timestamp such as `2026-12-29 19:30`.

If you started Nagi in the repository root, run this command to try the example.

```vim
:luafile scripts/markdown-updated.lua
```

To load the example at startup, save it as `lua/markdown-updated.lua` in your Neovim configuration directory.
Add the following line to `init.lua`.

```lua
if vim.g.nagi then require('markdown-updated') end
```

The timestamp reflects the file's modification time on disk.
It updates when you save or reload the file. Unsaved edits leave it unchanged.
The example uses `nagi.tag` to display the label without writing it to the file.
The label stays visible even when you turn off the preview.
