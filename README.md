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

## Cursor animation

The cursor stretches as it moves. These are the defaults in
`~/.config/nagi/config.toml` (or `$XDG_CONFIG_HOME/nagi/config.toml`).

```toml
[cursor]
smear = true
duration = 0.12
easing = "scroll"
```

Set `smear = false` or `duration = 0` to disable the effect. Duration is in
seconds from 0 to 10. The cursor follows changes to scroll easing by default.
For an independent curve, choose a scroll preset such as `"linear"`, `"quad-out"`
or `"spring"`, or replace `easing` with `bezier = [0.22, 1, 0.36, 1]`.

In Lua, set `nagi.g.cursor_smear`, `nagi.g.cursor_duration` or
`nagi.g.cursor_easing` while Nagi is running. The easing accepts a preset,
`"scroll"` or a four-number table. Assign `nil` to restore a startup value.

## PDF cursor

To hide the orange cursor in PDF views, add this to `~/.config/nagi/config.toml`.

```toml
[pdf]
cursor = false
```

The cursor is visible by default. Navigation still follows the current character,
and search matches and Visual selections remain highlighted. Set
`nagi.g.pdf_cursor` to `false` or `true` to update open PDFs immediately, or
assign `nil` to restore the startup setting.
