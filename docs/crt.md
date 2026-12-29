# Set window padding for CRT mode

When you enable CRT mode, Nagi switches from `[window_padding]` to `[effects.crt.padding]`.
CRT padding defaults to 0 pixels on all four sides.
If the border drawn by the shader is enough, you can omit the CRT padding settings.

This example in `~/.config/nagi/config.toml` sets the left and right padding to 12 pixels in normal mode and 2 pixels in CRT mode.

```toml
[window_padding]
left = 12
right = 12

[effects.crt]
enabled = true

[effects.crt.padding]
left = 2
right = 2
```

Use nonnegative integers for `top`, `bottom`, `right`, and `left`.
Each side you omit from the configuration defaults to 0.

Run `:NagiToggleCrt` to switch modes while Nagi is running.
Each mode keeps its own padding.
When you change individual sides in Lua, the other sides keep their current values.

```vim
:lua nagi.g.crt_padding = { top = 4, bottom = 4 }
:lua nagi.g.crt_padding = nil
```

The first command sets the top and bottom padding in CRT mode to 4 pixels.
The second restores all four sides to their startup values for CRT mode.
Use `nagi.g.window_padding` to change the padding in normal mode.
