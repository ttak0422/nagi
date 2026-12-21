<p align="center">
  <img src="assets/nagi.svg" alt="Nagi" width="128" height="128">
</p>

<p align="center">
  A native Neovim GUI for macOS · Work in progress
</p>

[![Nagi showing images and inline tags on the left and Mermaid diagrams on the right](assets/demo.png)](demo.md)

## Try the demo

Run this command from the repository root to open the [Markdown demo](demo.md).

```sh
nix run . -- --clean -S scripts/demo.lua
```

## Zoom a Markdown preview

Double-click a rendered Mermaid diagram, image or formula, or place the cursor
on it and run `:NagiMarkdownZoom`. Both fence lines count as part of a diagram.
The overlay opens with the whole preview in view. Use `+` / `-` or pinch to zoom,
`hjkl`, arrow keys, drag or scroll to pan, and `0` to fit. Close it with `q` or
`Esc`.

Nagi leaves your keymaps unchanged. This example uses **Ctrl+=** to zoom a
preview under the cursor or increase the current window's font size elsewhere.
Press **Ctrl+=** again in the overlay to zoom in further.

```lua
if vim.g.nagi then
  vim.keymap.set('n', '<C-=>', function()
    if not nagi.markdown.zoom() then
      nagi.set_font_size(0, math.min(128, nagi.get_font_size(0) + 1))
    end
  end)
end
```

`nagi.markdown.media_at_cursor()` returns `'mermaid'`, `'image'`, `'math'` or
`nil` without opening the overlay. `nagi.markdown.zoom()` returns `true` when
it requests a zoom. Both functions use the current window's rendered previews.
While the source is visible, including during editing or loading, the query
returns `nil` and `zoom()` returns `false`.
