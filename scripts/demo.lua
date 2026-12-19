-- Run from the repository root with nix run . -- --clean -S scripts/demo.lua
local api = vim.api
vim.cmd.drop('demo.md')
local buf = api.nvim_get_current_buf()
if vim.b[buf].demo_tags then return end

vim.cmd.NagiMarkdown()
local row = vim.fn.search('^NAGI  /', 'cw') - 1
vim.cmd('normal! zt')
local header = api.nvim_get_current_line()
local dark = vim.o.background == 'dark'
local teal = dark and '#65dfcd' or '#12667b'
local orange = dark and '#ffb478' or '#ab491f'

nagi.svg(buf, row, 0, {
  width = 4,
  source = ([[<svg xmlns="http://www.w3.org/2000/svg" width="80" height="48">
    <path d="M4 17 Q13 5 22 17 T40 17 T58 17 M4 31 Q13 19 22 31 T40 31 T58 31"
      stroke="%s" stroke-width="4" stroke-linecap="round" fill="none"/>
  </svg>]]):format(teal),
})

-- Keep the Markdown links useful when the document is opened on its own.
local ns = api.nvim_create_namespace('nagi.demo')
local colors = {
  ['Inline SVG'] = { '#103148', '#65dfcd' },
  Diff = { orange },
  Flowchart = { teal },
  ['Sequence diagram'] = { '#f8f7f1', '#12667b' },
}
for start, label, stop in header:gmatch('()%[([%w ]+)%]%(#[%w-]+%)()') do
  local color = colors[label]
  api.nvim_buf_set_extmark(buf, ns, row, start - 1, {
    end_col = stop - 1, conceal = '', priority = 300,
  })
  nagi.tag(buf, row, start - 1, {
    text = label, foreground = color[1], background = color[2], radius = 9,
    on_click = function()
      vim.fn.search([[^##\+ ]] .. label .. '$', 'ws')
      vim.cmd('normal! zt')
    end,
  })
end
vim.b[buf].demo_tags = true
