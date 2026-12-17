# Lua

通常のテキストはエディタの配色を使います。

```lua
-- ウィンドウごとに文字サイズを調整
local function zoom(win, delta)
  local size = nagi.get_font_size(win)
  nagi.set_font_size(win, math.max(8, size + delta))
end

vim.keymap.set("n", "+", function() zoom(0, 1) end)
```

## 設定例

```lua
local options = { enabled = true, theme = "dark" }
print(options.theme)
```
