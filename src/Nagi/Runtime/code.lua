-- Keep editor highlights intact. Only paint visible source ranges.
local api = vim.api
local ns = api.nvim_create_namespace('nagi.code')
local views = {}
local palettes = {
  dark = { bg = '#161b22', fg = '#e6edf3', edge = '#31455c', add = '#15392c', del = '#492631', muted = '#9198a1',
    keyword = '#ff7b72', literal = '#79c0ff', string = '#a5d6ff', call = '#d2a8ff', type = '#ffa657' },
  light = { bg = '#f6f8fa', fg = '#1f2328', edge = '#e1e9f1', add = '#dafbe1', del = '#ffebe9', muted = '#59636e',
    keyword = '#cf222e', literal = '#0550ae', string = '#0a3069', call = '#6639ba', type = '#953800' },
}
local roles = {
  keyword = 'keyword', operator = 'keyword', comment = 'muted', string = 'string',
  character = 'string', number = 'literal', boolean = 'literal', constant = 'literal',
  ['function'] = 'call', constructor = 'call', type = 'type', tag = 'type',
  ['variable.builtin'] = 'literal', ['variable.parameter'] = 'type',
}
local function colors()
  local p = palettes[vim.o.background]
  api.nvim_set_hl(0, 'NagiCode', { bg = p.bg, fg = p.fg })
  api.nvim_set_hl(0, '@nagi.strong.markdown_inline', { bold = true })
  api.nvim_set_hl(0, '@nagi.emphasis.markdown_inline', { italic = true })
  api.nvim_set_hl(0, '@nagi.strike.markdown_inline', { strikethrough = true })
  api.nvim_set_hl(0, '@nagi.link.markdown_inline', { fg = p.literal, underline = true })
  api.nvim_set_hl(0, '@nagi.code.markdown_inline', { bg = p.edge, fg = p.fg })
  api.nvim_set_hl(0, 'NagiCodeTab', { bg = p.edge, fg = p.fg })
  api.nvim_set_hl(0, 'NagiCodeAdd', { bg = p.add })
  api.nvim_set_hl(0, 'NagiCodeDelete', { bg = p.del })
  for role in pairs(p) do
    api.nvim_set_hl(0, 'NagiCode_' .. role, { fg = p[role] })
  end
end

local function band(buf, first, stop, name)
  if first >= stop then return end
  api.nvim_buf_set_extmark(buf, ns, first, 0, {
    end_row = stop, hl_eol = true, hl_group = name, priority = 130, ephemeral = true,
  })
end

local function paint(buf, tree, lang, first, stop, source, offset)
  source, offset = source or buf, offset or 0
  local query = vim.treesitter.query.get(lang, 'highlights')
  if not query then return end
  for id, node, metadata in query:iter_captures(tree:root(), source, first-offset, stop-offset) do
    local name = query.captures[id]
    local role = roles[name] or roles[name:match('^[^.]+')]
    if role then
      local sr, sc, _, er, ec = unpack(vim.treesitter.get_range(node, source, metadata[id]))
      sr, er = sr + offset, er + offset
      if sr < first then sr, sc = first, 0 end
      if er >= stop then er, ec = stop, 0 end
      if sr < er or (sr == er and sc < ec) then
        api.nvim_buf_set_extmark(buf, ns, sr, sc, {
          end_row = er, end_col = ec, hl_group = 'NagiCode_' .. role,
          priority = 135, ephemeral = true,
        })
      end
    end
  end
end

local function fence(buf, row, line, title, editing)
  if not title or editing then band(buf, row, row+1, 'NagiCode') end
  if editing then return end
  local chunks = {}
  if title then chunks[1] = { ' ' .. title .. ' ', 'NagiCodeTab' } end
  local width = vim.fn.strdisplaywidth(line) - (title and vim.fn.strdisplaywidth(title)+2 or 0)
  if width > 0 then chunks[#chunks+1] = { (' '):rep(width), title and 'Normal' or 'NagiCode' } end
  api.nvim_buf_set_extmark(buf, ns, row, 0, {
    virt_text = chunks, virt_text_pos = 'overlay', priority = 200, ephemeral = true,
  })
end

-- Extended info strings don't reliably select the intended injected parser.
-- Keep byte columns intact when stripping diff markers for the language query.
local function syntax(view, buf, row, ending, lang, diff)
  if view.cache[row] ~= nil then return view.cache[row] end
  view.cache[row] = false
  if not lang or not lang:match('^[%w_+%.%-]+$') then return end
  local lines = api.nvim_buf_get_lines(buf, row+1, ending, false)
  if diff then
    for i, line in ipairs(lines) do
      lines[i] = line:match('^[+%->< ]') and (' ' .. line:sub(2)) or ''
    end
  end
  local source = table.concat(lines, '\n')
  lang = vim.treesitter.language.get_lang(lang) or lang
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, lang)
  if ok and parser then
    view.cache[row] = { tree = parser:parse()[1], source = source, lang = lang }
  end
  return view.cache[row]
end

local changes = { ['+'] = 'NagiCodeAdd', ['>'] = 'NagiCodeAdd',
  ['-'] = 'NagiCodeDelete', ['<'] = 'NagiCodeDelete' }

local function block(view, win, buf, row, ending, first, stop)
  local line = api.nvim_buf_get_lines(buf, row, row+1, false)[1]
  local info = vim.trim(line:match('^[~`]+(.*)'))
  local diff = info == 'diff' or info:match('^diff%s') ~= nil
  local spec = diff and info:sub(5):match('^%s*(.*)') or info
  local lang, title = spec:match('^([^:%s]*):%s*(.+)$')
  lang = lang or spec:match('^%S+')
  if info:match('^%S+') == 'mermaid' then return end
  local editing = win == api.nvim_get_current_win() and api.nvim_get_mode().mode:match('^[iR]')
    and api.nvim_win_get_cursor(win)[1]-1
  if row >= first then fence(buf, row, line, title, editing == row) end
  if ending < stop then
    fence(buf, ending, api.nvim_buf_get_lines(buf, ending, ending+1, false)[1], nil, editing == ending)
  end
  local a, b = math.max(first, row+1), math.min(stop, ending)
  if a >= b then return end
  band(buf, a, b, 'NagiCode')
  if diff then
    for i, text in ipairs(api.nvim_buf_get_lines(buf, a, b, false)) do
      local hl = changes[text:sub(1,1)] or (text:match('^@@') and 'NagiCode_literal')
      if hl then
        api.nvim_buf_set_extmark(buf, ns, a+i-1, 0, {
          end_col = #text, hl_group = hl, priority = 131, ephemeral = true,
        })
      end
    end
  end
  if title or diff then
    local parsed = syntax(view, buf, row, ending, lang, diff)
    if parsed then paint(buf, parsed.tree, parsed.lang, a, b, parsed.source, row+1) end
  else
    local range = { a, 0, b-1, 0 }
    local child = view.parser:language_for_range(range)
    if child ~= view.parser then
      local tree = child:tree_for_range(range, { ignore_injections = true })
      if tree then paint(buf, tree, child:lang(), a, b) end
    end
  end
end

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, _, buf, top, bottom)
    local view = views[buf]
    if not view then return false end
    local tick = api.nvim_buf_get_changedtick(buf)
    if view.tick ~= tick then view.tick, view.cache = tick, {} end
    view.tree = view.parser:parse({ top, bottom + 1 })[1]
    return view.tree ~= nil
  end,
  on_range = function(_, win, buf, first, _, last, col)
    local view = views[buf]
    local stop = math.min(api.nvim_buf_line_count(buf), last + (col > 0 and 1 or 0))
    if not view.fences then
      band(buf, first, stop, 'NagiCode')
      paint(buf, view.tree, view.parser:lang(), first, stop)
      return
    end
    for _, node in view.fences:iter_captures(view.tree:root(), buf, first, stop) do
      local row, indent = node:start()
      local close = node:named_child(node:named_child_count() - 1)
      if indent == 0 and close and close:type() == 'fenced_code_block_delimiter' and close:start() > row then
        block(view, win, buf, row, close:start(), first, stop)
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
  if views[buf] then return set_view(buf) end
  local parser = vim.treesitter.get_parser(buf)
  if not parser then return vim.notify('No parser for this filetype', vim.log.levels.WARN) end
  set_view(buf, parser)
end, { desc = 'Toggle code background and syntax palette' })

api.nvim_create_autocmd('BufWipeout', { callback = function(ev) views[ev.buf] = nil end })
api.nvim_create_autocmd('ColorScheme', { callback = function() if next(views) then colors() end end })
api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = function()
  if next(views) then colors() end
end })
return set_view
