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

## Resize a Markdown preview

Use `nagi.markdown.get_media_size(win)` to read the displayed width in logical
points of the Mermaid diagram, image or formula under the cursor. It returns
`nil` on ordinary text and while the source is visible. Both fence lines count
as part of a diagram. Pass `0` for the current window.

`nagi.markdown.set_media_size(win, width)` resizes that occurrence in the
document, preserving its aspect ratio. Pass `nil` to restore automatic sizing.
It returns `false` if there is no rendered preview under the cursor. The size
is local to the window and fits within the available space. Inline previews
in running text stay within one line.

Nagi leaves your keymaps unchanged. This example applies the same multiplier
to the preview under the cursor or the window's font size elsewhere.

```lua
if vim.g.nagi then
  local function zoom(factor)
    return function()
      local width = nagi.markdown.get_media_size(0)
      if width then
        nagi.markdown.set_media_size(0, width * factor)
      else
        local size = nagi.get_font_size(0) * factor
        nagi.set_font_size(0, math.max(1, math.min(128, size)))
      end
    end
  end
  local step = 1.1
  vim.keymap.set('n', '<C-=>', zoom(step))
  vim.keymap.set('n', '<C-+>', zoom(step))
  vim.keymap.set('n', '<C-->', zoom(1 / step))
end
```

`nagi.markdown.zoom(factor)` and `:NagiMarkdownZoom [factor]` multiply the
current width in place. The default factor is 1.1. For example, use
`:NagiMarkdownZoom 0.8` to shrink a diagram or `:NagiMarkdownZoom reset` to
restore automatic sizing.

`nagi.markdown.media_at_cursor()` returns `'mermaid'`, `'image'`, `'math'` or
`nil`. To inspect a preview in a separate overlay, double-click it, run
`:NagiMarkdownOverlay` or call `nagi.markdown.open_overlay()`. Use `+` / `-` or pinch to
zoom, `hjkl`, arrow keys, drag or scroll to pan, and `0` to fit. Close the
overlay with `q` or `Esc`.

## Full screen

Run `:NagiToggleFullscreen` or call `nagi.toggle_fullscreen()` to enter or
leave macOS full screen. To use the same mapping for both, add this to your
`init.lua`.

```lua
if vim.g.nagi then
  vim.keymap.set('n', '<leader>f', nagi.toggle_fullscreen)
end
```

## Startup environment

When your login shell is zsh, Nagi.app starts it in non-interactive login mode.
Use `~/.zprofile` (or `$ZDOTDIR/.zprofile`) to export variables such as `PATH`,
`XDG_CONFIG_HOME` and `NAGI_NVIM`. The app skips `.zshrc`.

The `nagi` command and `nix run .` inherit the terminal's environment without
running the login shell again.
