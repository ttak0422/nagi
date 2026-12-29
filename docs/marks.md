# Draw boxes around matching words

Place the cursor on `hello` in Nagi and run `:NagiMark`.
Nagi draws a box around every occurrence of `hello` in the current buffer.
The boxes stay in place when you move to another word.
Run the command again on any occurrence of `hello` to remove all its boxes.

| Command | Effect |
| --- | --- |
| `:NagiMark` | Toggles boxes for the word under the cursor. Does nothing on whitespace or a separator. |
| `:NagiMark hello` | Toggles boxes for `hello` without moving the cursor. |
| `:NagiMarkClear` | Removes all word boxes in the current buffer. |

Matches are case-sensitive and use Neovim's [word boundaries](https://neovim.io/doc/user/pattern/#%2F%5C%3C) and the buffer's `'iskeyword'` setting.
With the default settings, `hello` matches in `hello()` and in comments.
It does not match `Hello`, `hello_world`, or `helloworld`.
Marking a word leaves the search pattern, search history, and buffer text unchanged.

If you open the same buffer in multiple splits, each split shows boxes around its visible matches.
Nagi checks for matches each time it redraws the visible text, so the boxes follow your edits.
If a word wraps, each screen line gets its own box.
Marks persist when you switch buffers. Unloading the buffer clears its marks.

## Mark words with Lua

You can connect marked words with [labeled arrows](arrows.md).

Use `add` when a script or an AI agent may mark the same word more than once.
If the word is already marked, specifying a color changes only that word's boxes.
Omit the color to keep the existing one.

### Set a color for each word

```lua
nagi.mark.add("hello",       { color = "#ffbb57" })
nagi.mark.add("greeting",    { color = "#7dc5ff" })
nagi.mark.add("hello_world", { color = "#ff829b" })
```

For `color`, use a `"#RRGGBB"` string, an RGB integer such as `0xffbb57`, or a Neovim color name such as `"orange"`.
To choose separate colors for dark and light themes, supply both `dark` and `light`.
Changing `'background'` also updates the boxes already on screen.

```lua
local accent = { dark = "#ffbb57", light = "#a45400" }
nagi.mark.add("hello", { color = accent })
nagi.mark.toggle({ color = accent })  -- Toggle the word under the cursor.
nagi.mark.add("hello", { color = "default" })  -- Restore the default color for this word.
```

### Change the default box color

`set_default_color` applies to every box without a custom color across all buffers, including boxes you create with `:NagiMark`.
The setting persists when you change color schemes.

```lua
nagi.mark.set_default_color({ dark = "#65dfc6", light = "#007568" })
nagi.mark.set_default_color("#ffbb57")  -- Use one color for both backgrounds.
nagi.mark.set_default_color(nil)        -- Restore Nagi's built-in colors.
```

A color scheme can set the default box color with the `sp` attribute of the `NagiMark` highlight group.
If you set a color with `set_default_color`, it takes precedence when the color scheme loads.

### Choose a buffer

Omit the buffer number to use the current buffer.
You can assign different colors to the same word in different buffers.

```lua
local buf = vim.api.nvim_get_current_buf()
nagi.mark.add("hello", buf)
nagi.mark.add("world", { buf = buf, color = "#7dc5ff" })
nagi.mark.remove("hello", buf)
nagi.mark.clear(buf)
```

### Draw a box around a single range

To draw a box in the default color, create an [extmark](https://neovim.io/doc/user/api/#nvim_buf_set_extmark()) in your own namespace with the `NagiMark` highlight group.
If the first line reads `hello world`, this example draws a box around just the first `hello`.
Rows and columns start at zero. Columns count UTF-8 bytes, and the end column is exclusive.

```lua
local ns = vim.api.nvim_create_namespace("agent-search")
local buf = vim.api.nvim_get_current_buf()
local id = vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
  end_col = 5, hl_group = "NagiMark", priority = 1, invalidate = true,
})
-- Remove the box yourself when you are done.
-- vim.api.nvim_buf_del_extmark(buf, ns, id)
```

## Map keys

Nagi provides no default key mappings for word boxes.
This example uses `<leader>m` for the default box color and `<leader>M` for orange.
On a marked word, either mapping removes the boxes for that word.

```lua
if vim.g.nagi then
  vim.keymap.set("n", "<leader>m", nagi.mark.toggle)
  vim.keymap.set("n", "<leader>M", function()
    nagi.mark.toggle({ color = "#ffbb57" })
  end)
end
```

Word boxes use [redraw range notifications](https://neovim.io/doc/user/api/#nvim_set_decoration_provider()) in Neovim 0.12 or later.
Nagi draws the boxes around text in editor buffers. Boxes do not appear on images or PDF content.
