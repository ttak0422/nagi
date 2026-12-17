-- Keep editor highlights intact. Only paint visible source ranges.
local api = vim.api
local ns = api.nvim_create_namespace('nagi.code')
local views = {}
local palettes = {
  dark = { bg = '#161b22', fg = '#e6edf3', edge = '#21262d', muted = '#9198a1',
    keyword = '#ff7b72', literal = '#79c0ff', string = '#a5d6ff', call = '#d2a8ff', type = '#ffa657' },
  light = { bg = '#f6f8fa', fg = '#1f2328', edge = '#eaeef2', muted = '#59636e',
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
  api.nvim_set_hl(0, 'NagiCodeFence', { bg = p.edge, fg = p.muted })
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

local function paint(buf, tree, lang, first, stop)
  local query = vim.treesitter.query.get(lang, 'highlights')
  if not query then return end
  for id, node, metadata in query:iter_captures(tree:root(), buf, first, stop) do
    local name = query.captures[id]
    local role = roles[name] or roles[name:match('^[^.]+')]
    if role then
      local sr, sc, _, er, ec = unpack(vim.treesitter.get_range(node, buf, metadata[id]))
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

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, _, buf, top, bottom)
    local view = views[buf]
    if not view then return false end
    view.tree = view.parser:parse({ top, bottom + 1 })[1]
    return view.tree ~= nil
  end,
  on_range = function(_, _, buf, first, _, last, col)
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
        local ending = close:start()
        local lang = api.nvim_buf_get_lines(buf, row, row+1, false)[1]:match('^[`~]+%s*(%S+)')
        if lang ~= 'mermaid' then
          if row >= first then band(buf, row, row+1, 'NagiCodeFence') end
          if ending < stop then band(buf, ending, ending+1, 'NagiCodeFence') end
          local a, b = math.max(first, row+1), math.min(stop, ending)
          if a < b then
            band(buf, a, b, 'NagiCode')
            local child = view.parser:language_for_range({ a, 0, b-1, 0 })
            if child ~= view.parser then
              local tree = child:tree_for_range({ a, 0, b-1, 0 }, { ignore_injections = true })
              if tree then paint(buf, tree, child:lang(), a, b) end
            end
          end
        end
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
