-- From the repository root: nvim --clean -l benchmarks/markdown-bench.lua
-- Measures synchronous parsing and decoration only, without a GUI or RPC.
local api = vim.api
_G.nagi = {}
vim.opt.runtimepath:append(vim.fn.getcwd() .. '/src/Nagi/Runtime')
require('nagi.markdown').setup()

local lines = {}
for i = 1, 1000 do
  vim.list_extend(lines, { '## 見出し ' .. i, '', '**太字** and *italic* and ~~strike~~', '', '- [ ] todo', '' })
end
api.nvim_buf_set_lines(0, 0, -1, false, lines)
vim.bo.filetype = 'markdown'

local function measure(cb)
  local start = vim.uv.hrtime()
  cb()
  return (vim.uv.hrtime() - start) / 1e6
end

local elapsed = measure(vim.cmd.NagiMarkdown)
local edits = {}
for i = 1, 7 do
  edits[i] = measure(function()
    api.nvim_buf_set_lines(0, 2, 3, false, { 'hello ' .. i })
    api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
  end)
end
table.sort(edits)
local ns = api.nvim_get_namespaces()['nagi.markdown']
local marks = api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
print(('lines=%d open=%.2fms median_edit=%.2fms marks=%d'):format(#lines, elapsed, edits[4], #marks))
