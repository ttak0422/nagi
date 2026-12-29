# Add labels to arrows

Set an arrow's `label` to the text you want to display.
Nagi displays the first line in semibold. Use `\n` to add a line break. Subsequent lines use a slightly smaller font.
The label matches the color of the arrow. Omit `label` to draw the arrow alone.

If the first line of the current buffer reads `hello world`, this example draws an arrow from `hello` to `world`.

```lua
nagi.annotations.replace("demo", {
  arrows = {{
    from = { range = { 0, 0, 0, 5 } },
    to   = { range = { 0, 6, 0, 11 } },
    label = "① send_to_claude\nForward the request",
    color = { dark = "#87b5ff", light = "#315ab6" },
  }},
})
```

If there is too little space between the words, the arrow curves above or below them.
For distant endpoints, Nagi places the label along the arrow.
To point to a single location, omit `from`. The label appears at the tail of the arrow.

Nagi keeps labels away from the edges of the window and other labels.
Where several arrows meet, Nagi may leave a gap in the line for the label.
Nagi truncates long lines and hides the label if it cannot fit.

## Add, replace, or remove arrows

The first argument to `replace` names the annotation group.
Reuse the name to replace all arrows in that group.
Other groups and [word boxes](marks.md) stay in place.
If any input is invalid, `replace` raises an error and keeps the original group.

```lua
-- Replace the group with a short arrow pointing at the first "hello".
nagi.annotations.replace("demo", {
  arrows = {{ to = { range = { 0, 0, 0, 5 } }, label = "Start here" }},
})

nagi.annotations.clear("demo")
```

For `color`, use a `"#RRGGBB"` string, an RGB integer, a Neovim color name, or a table with both `dark` and `light` colors.
The default is a shade of orange that adjusts to the background.

Arrows leave the buffer text, search history, and cursor position unchanged.
Clicks on a label pass through to the view underneath.

## Draw arrows across splits

Set `buf` to the buffer number. Omit it or use `0` for the current buffer.
Specify `range` as `{ start_row, start_col, end_row, end_col }`.
Rows and columns start at zero. Columns count UTF-8 bytes, and the end position is exclusive.
Each range must cover a nonempty part of a single line.
To reuse an endpoint, give it a name in `ranges`.

In the left split, open `clients.txt` with `muse` at the start of line 1 and `dot` at the start of line 3.
In the right split, open `server.txt` with `worker` at the start of line 2.

```lua
local left, right = vim.fn.bufnr("clients.txt"), vim.fn.bufnr("server.txt")
nagi.annotations.replace("flow", {
  ranges = {
    worker = { buf = right, range = { 1, 0, 1, 6 } },
  },
  arrows = {
    { from = { buf = left, range = { 0, 0, 0, 4 } }, to = "worker", label = "① send_to_claude" },
    { from = "worker", to = { buf = left, range = { 2, 0, 2, 3 } }, label = "② fire\nAnthropic API" },
  },
})
```

Nagi uses Neovim extmarks to track text as you edit and scroll.
When an endpoint moves out of view, Nagi hides both the arrow and its label.
They reappear when the endpoints are visible again, as long as the buffers stay loaded.
Unloading a text buffer removes all arrows connected to it.

If multiple splits show the same range, specify the target window on the endpoint with `win = vim.api.nvim_get_current_win()`.
Without `win`, Nagi hides the arrow while the target is ambiguous.

## Point to an image or a PDF

For an image opened as a file, use relative coordinates.
The top-left corner is `(0, 0)` and the bottom-right corner is `(1, 1)`.
For a PDF, wait for the file to load, then specify a `range` in the extracted text.
Both types of endpoint work with `from` and `to`.

```lua
-- Point to a spot on the right side of the image in the current buffer.
nagi.annotations.replace("chart", {
  arrows = {{
    to = { kind = "image", u = 0.71, v = 0.50 },
    label = "③ Peak\nReading at 05:30",
  }},
})

-- In another split, the first line of manual.pdf starts with "Alpha".
local pdf = vim.fn.bufnr("manual.pdf")
nagi.annotations.replace("reference", {
  arrows = {{ to = { kind = "pdf", buf = pdf, range = { 0, 0, 0, 5 } }, label = "Reference" }},
})
```

Arrows require Neovim 0.12 or later and work across regular splits in the same Nagi window.
You cannot target images embedded in Markdown or elements on a web page.
