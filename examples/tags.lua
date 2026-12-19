-- :luafile examples/tags.lua
vim.cmd.new()
local buf = vim.api.nvim_get_current_buf()
vim.bo[buf].buftype = 'nofile'
vim.bo[buf].bufhidden = 'wipe'

local stations = {
  { '北の岬', '05:30', 82 },
  { '入江',   '06:00', 15 },
  { '港',     '06:30', 7 },
}
local function readings(cm)
  local lines = {}
  for i, station in ipairs(stations) do
    local value = cm and ('%d cm'):format(station[3]) or ('%.2f m'):format(station[3] / 100)
    lines[i] = station[1] .. (' '):rep(10 - vim.fn.strdisplaywidth(station[1])) .. value
  end
  return lines
end

local lines = { ' 波の観測記録', '', '波高  ' }
vim.list_extend(lines, readings(false))
vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
nagi.svg(buf, 0, 0, {
  width = 3,
  source = [[<svg xmlns="http://www.w3.org/2000/svg" width="60" height="36">
    <path d="M3 13 Q12 3 21 13 T39 13 T57 13 M3 25 Q12 15 21 25 T39 25 T57 25"
      fill="none" stroke="#219eaa" stroke-width="4" stroke-linecap="round"/>
  </svg>]],
})

for i, station in ipairs(stations) do
  nagi.tag(buf, i + 2, 0, { text = station[2], foreground = '#219eaa', radius = 8 })
end

local cm = false
nagi.tag(buf, 2, #'波高  ', {
  text = 'm ⇄ cm', foreground = '#ffffff', background = '#12667b', radius = 8,
  on_click = function(buffer, row)
    cm = not cm
    for i, line in ipairs(readings(cm)) do
      local col = #stations[i][1]
      vim.api.nvim_buf_set_text(buffer, row + i, col, row + i, -1, { line:sub(col + 1) })
    end
  end,
})
