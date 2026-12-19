-- Run as the init file so the check observes what user configuration sees.
local identified = vim.g.nagi == true
local replies = {}
vim.api.nvim_create_autocmd('TermResponse', {
  callback = function(ev)
    local seq = ev.data.sequence
    if seq:match('^\27%]11;') or seq == '\27[0n' then
      table.insert(replies, seq)
    end
  end,
})

-- Verify that the packaged runtime extends Neovim's own language trees only
-- while the current buffer has a preview. No rendered colors are needed here.
local function check_preview()
  local api = vim.api
  local function sample()
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(buf, 0, -1, false, {
      '~~~lua:file.lua', 'local a = 1', '~~~',
      '~~~diff lua', '-local b = 2', '+local b = 3', '~~~',
    })
    vim.bo[buf].filetype = 'markdown'
    vim.treesitter.start(buf, 'markdown')
    return buf
  end
  local function check(buf, enabled)
    vim.treesitter.get_parser(buf):parse(true)
    for _, row in ipairs({ 1, 4, 5 }) do
      local found = false
      for _, capture in ipairs(vim.treesitter.get_captures_at_pos(buf, row, 1)) do
        if capture.lang == 'lua' and capture.capture == 'keyword' then found = true end
      end
      assert(found == enabled, 'Unexpected injection at row ' .. row)
    end
  end
  local buf, other = sample(), sample()
  api.nvim_set_current_buf(buf)
  check(buf, false)
  vim.cmd.NagiMarkdown()
  check(buf, true)
  check(other, false)
  vim.cmd.NagiMarkdown()
  check(buf, false)

  -- A performance-oriented host may disable all inline injections before
  -- FileType and cache that parser. Only the active preview should opt back in.
  local ts = vim.treesitter
  ts.query.set('markdown', 'injections', [[
    (fenced_code_block (info_string (language) @injection.language)
      (code_fence_content) @injection.content)
  ]])
  local restricted = sample()
  api.nvim_set_current_buf(restricted)
  api.nvim_buf_set_lines(restricted, 0, 0, false, { '**太字** *斜体*', '' })
  local host = ts.get_parser(restricted)
  host:parse(true)
  assert(not host:children().markdown_inline)
  for _ = 1, 2 do
    vim.cmd.NagiMarkdown()
    local preview = ts.highlighter.active[restricted].tree
    assert(preview:children().markdown_inline, 'Preview lost inline Markdown')
    local labels = {}
    local ns = api.nvim_get_namespaces()['nagi.markdown']
    for _, mark in ipairs(api.nvim_buf_get_extmarks(restricted, ns, {0,0}, {0,-1}, {details=true})) do
      labels[mark[4].hl_group] = true
    end
    assert(labels.NagiStrong and labels.NagiEmphasis, 'Missing preview typography')
    assert(ts.get_parser(restricted) == host and not host:children().markdown_inline)
    vim.cmd.NagiMarkdown()
    assert(ts.highlighter.active[restricted].tree == host, 'Host parser was not restored')
  end
end

local function verify()
  local win = vim.api.nvim_get_current_win()
  local base = nagi.get_font_size(win)
  assert(not pcall(nagi.set_font_size, -1, 18))
  assert(not pcall(nagi.set_font_size, 0, 0))
  assert(not pcall(nagi.set_font_size, 0, 129))
  assert(not pcall(nagi.set_font_size, 0, 0/0))
  assert(nagi.get_font_size(0) == base)
  vim.api.nvim_ui_send('\27]11;?\7\27[5n\27]11;?\27\\')
  local ready = vim.wait(1000, function() return #replies >= 3 end, 5)
  local messages = vim.fn.execute('messages')
  local ok = identified and not messages:find('E1568') and ready
    and replies[1]:match('^\27%]11;rgb:%x%x/%x%x/%x%x$')
    and replies[2] == '\27[0n' and replies[3] == replies[1]
  if vim.env.NAGI_CASE then
    ok = ok and vim.env.NAGI_WRAPPED == '1'
      and vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)) == vim.uv.fs_realpath(vim.env.NAGI_CASE)
      and vim.api.nvim_get_current_line() == 'test'
  end
  if not ok then
    io.stderr:write(vim.inspect({
      nagi = identified, messages = messages, replies = replies,
      wrapped = vim.env.NAGI_WRAPPED, expected = vim.env.NAGI_CASE,
      actual = vim.api.nvim_buf_get_name(0), line = vim.api.nvim_get_current_line(),
    }), '\n')
  end
  local passed, err = pcall(check_preview)
  if not passed then io.stderr:write(tostring(err), '\n') end
  vim.cmd(ok and passed and 'qa!' or 'cquit 1')
end

-- Wait until Neovim has opened the argument file, even on a cold start.
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function() vim.defer_fn(verify, 100) end,
})
