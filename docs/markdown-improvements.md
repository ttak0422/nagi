# Preview Markdown in Nagi

Open a Markdown file and run `:NagiMarkdown` to turn the preview on or off.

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
