-- Run from the repository root with nix run . -- --clean -S scripts/demo.lua
local api = vim.api
vim.cmd.drop('demo.md')
local buf = api.nvim_get_current_buf()
if vim.b[buf].demo_tags then return end

local ns = api.nvim_create_namespace('nagi.demo')
local teal = vim.o.background == 'dark' and '#65dfcd' or '#12667b'
local colors = {
  ['Inline SVG'] = { '#103148', '#65dfcd' },
  Flowchart = { teal },
  ['Sequence diagram'] = { '#f8f7f1', '#12667b' },
}
local wave = ([[<svg xmlns="http://www.w3.org/2000/svg" width="80" height="48">
  <path d="M4 17 Q13 5 22 17 T40 17 T58 17 M4 31 Q13 19 22 31 T40 31 T58 31"
    stroke="%s" stroke-width="4" stroke-linecap="round" fill="none"/>
</svg>]]):format(teal)

-- Reloading can retain extmarks at the previous header's byte offsets.
local remove = {}
local last_row, last_header
local function refresh(ev)
  local reload = not ev or ev.event == 'BufReadPost'
  if reload and vim.fn.exists('#NagiMarkdown' .. buf) == 0 and not vim.b[buf].nagi_markdown_disabled then
    vim.cmd.NagiMarkdown()
  end
  local row = vim.fn.search('^NAGI  /', 'cnw') - 1
  local header = row >= 0 and vim.fn.getline(row + 1) or ''
  if not reload and row == last_row and header == last_header then return end
  last_row, last_header = row, header
  for _, clear in ipairs(remove) do clear() end
  remove = {}
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if row < 0 then return end

  remove[1] = nagi.svg(buf, row, 0, { width = 4, source = wave })
  for start, label, stop in header:gmatch('()%[([%w ]+)%]%(#[%w-]+%)()') do
    local color = colors[label] or { teal }
    api.nvim_buf_set_extmark(buf, ns, row, start - 1, {
      end_col = stop - 1, conceal = '', priority = 300,
    })
    remove[#remove + 1] = nagi.tag(buf, row, start - 1, {
      text = label, foreground = color[1], background = color[2], radius = 9,
      on_click = function()
        vim.fn.search('^## ' .. label .. '$', 'ws')
        vim.cmd('normal! zt')
      end,
    })
  end
end

refresh()
api.nvim_create_autocmd({ 'BufReadPost', 'TextChanged', 'InsertLeave' }, {
  buffer = buf, callback = refresh,
})
vim.b[buf].demo_tags = true
if last_row >= 0 then
  api.nvim_win_set_cursor(0, { last_row + 1, 0 })
  vim.cmd('normal! zt')
end
