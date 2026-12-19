-- Keep editor highlights intact. Only paint visible source ranges.
local api = vim.api
local ns = api.nvim_create_namespace('nagi.code')
local views = {}
local defaults = {
  dark = {
    background = '#161b22', tab_background = '#31455c', tab_foreground = '#e6edf3',
  },
  light = {
    background = '#f6f8fa', tab_background = '#e1e9f1', tab_foreground = '#1f2328',
  },
}
local palettes = defaults

local function colors()
  local p = palettes[vim.o.background]
  api.nvim_set_hl(0, 'NagiCodeFile', { bg = defaults[vim.o.background].background })
  api.nvim_set_hl(0, 'NagiCode', { bg = p.background })
  api.nvim_set_hl(0, 'NagiCodeTop', { fg = p.background })
  api.nvim_set_hl(0, 'NagiCodeBottom', { fg = p.background })
  api.nvim_set_hl(0, 'NagiCodeTab', { bg = p.tab_background, fg = p.tab_foreground })
end

local function band(buf, first, stop, name)
  if first >= stop then return end
  api.nvim_buf_set_extmark(buf, ns, first, 0, {
    -- Let injected languages (including diff) override the base background.
    end_row = stop, hl_eol = true, hl_group = name,
    priority = vim.hl.priorities.treesitter - 1, ephemeral = true,
  })
end

-- The filled half faces the code. Keep the filename tab at full height.
local function fence(buf, row, width, edge, title, editing)
  if editing then return band(buf, row, row+1, 'NagiCode') end
  local chunks = {}
  if title then
    local label = ' ' .. title .. ' '
    chunks[1] = { label, 'NagiCodeTab' }
    width = width - vim.fn.strdisplaywidth(label)
  end
  if width > 0 then
    chunks[#chunks+1] = { edge:rep(math.ceil(width / vim.fn.strdisplaywidth(edge))), edge == '▄' and 'NagiCodeTop' or 'NagiCodeBottom' }
  end
  api.nvim_buf_set_extmark(buf, ns, row, 0, {
    virt_text = chunks, virt_text_pos = 'overlay', priority = 200, ephemeral = true,
  })
end

local function block(win, buf, row, ending, first, stop, width)
  local line = api.nvim_buf_get_lines(buf, row, row+1, false)[1]
  local info = vim.trim(line:match('^[~`]+(.*)'))
  local spec = info:gsub('^diff%s+', '')
  local title = spec:match('^[^:%s]*:%s*(.+)$')
  local language = info:match('^%S+')
  if language == 'mermaid' or language == 'math' then return end
  local editing = win == api.nvim_get_current_win() and api.nvim_get_mode().mode:match('^[iR]')
    and api.nvim_win_get_cursor(win)[1]-1
  if row >= first then fence(buf, row, width, '▄', title, editing == row) end
  if ending < stop then
    fence(buf, ending, width, '▀', nil, editing == ending)
  end
  band(buf, math.max(first, row+1), math.min(stop, ending), 'NagiCode')
end

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, _, buf, top, bottom)
    local view = views[buf]
    if not view then return false end
    if not view.fences then return true end
    view.tree = view.parser:parse({ top, bottom + 1 })[1]
    return view.tree ~= nil
  end,
  on_range = function(_, win, buf, first, _, last, col)
    local view = views[buf]
    local stop = math.min(api.nvim_buf_line_count(buf), last + (col > 0 and 1 or 0))
    if not view.fences then
      band(buf, first, stop, 'NagiCodeFile')
      return
    end
    local width = api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
    for _, node in view.fences:iter_captures(view.tree:root(), buf, first, stop) do
      local row, indent = node:start()
      local close = node:named_child(node:named_child_count() - 1)
      if indent == 0 and close and close:type() == 'fenced_code_block_delimiter' and close:start() > row then
        block(win, buf, row, close:start(), first, stop, width)
      end
    end
  end,
})

local function set_view(buf, parser, fences)
  views[buf] = parser and { parser = parser, fences = fences } or nil
  if parser then colors() end
  api.nvim__redraw({ buf = buf, valid = false, flush = false })
end

api.nvim_create_user_command('NagiCode', function()
  local buf = api.nvim_get_current_buf()
  if vim.bo[buf].filetype == 'markdown' then return vim.cmd('NagiMarkdown') end
  if views[buf] then
    local owned = views[buf].highlighter
    if owned and vim.treesitter.highlighter.active[buf] == owned then vim.treesitter.stop(buf) end
    return set_view(buf)
  end
  local parser = vim.treesitter.get_parser(buf)
  if not parser then return vim.notify('No parser for this filetype', vim.log.levels.WARN) end
  set_view(buf, parser)
  if not vim.treesitter.highlighter.active[buf] then
    vim.treesitter.start(buf)
    views[buf].highlighter = vim.treesitter.highlighter.active[buf]
  end
end, { desc = 'Toggle code background and syntax highlighting' })

api.nvim_create_autocmd('BufWipeout', { callback = function(ev) views[ev.buf] = nil end })
api.nvim_create_autocmd('ColorScheme', { callback = function() if next(views) then colors() end end })
api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = function()
  if next(views) then colors() end
end })
return function(overrides)
  if overrides then
    palettes = {}
    for mode, palette in pairs(defaults) do
      palettes[mode] = vim.tbl_extend('force', palette, overrides.common, overrides[mode])
    end
  end
  return set_view
end
