-- Keep words per buffer. Let Neovim project matches onto visible cells in
-- each window, including wrapped rows, wide glyphs and inline decorations.
local api = vim.api
local ns = api.nvim_create_namespace('nagi.mark')
local buffers = {}
local mark = {}

local builtin = { dark = 0x65dfc6, light = 0x007568 }
local default = { name = 'NagiMark', users = 0 }
local override, default_style
local groups, free, serial = {}, {}, 0

local function rgb(value)
  if type(value) == 'string' then value = api.nvim_get_color_by_name(value) end
  assert(type(value) == 'number' and value % 1 == 0 and value >= 0 and value <= 0xffffff,
    'expected a color name, #RRGGBB or a 24-bit RGB integer')
  return value
end

local function palette(value)
  if type(value) == 'table' then return { dark = rgb(value.dark), light = rgb(value.light) } end
  local color = rgb(value)
  return { dark = color, light = color }
end

local function set_default()
  default_style = { sp = (override or builtin)[vim.o.background] }
  api.nvim_set_hl(0, default.name, default_style)
end

function mark.set_default_color(color)
  override = color ~= nil and palette(color) or nil
  set_default()
end

local function highlight()
  local current = api.nvim_get_hl(0, { name = default.name, create = false })
  if override or not next(current) or vim.deep_equal(current, default_style) then set_default() end
  for _, group in pairs(groups) do
    api.nvim_set_hl(0, group.name, { sp = group.colors[vim.o.background] })
  end
end

-- Neovim retains highlight names for the session. Share a group across
-- buffers and reuse its name once the last word with those colors goes away.
local function group_for(color)
  if color == nil or color == 'default' then return default end
  local colors = palette(color)
  local key = colors.dark .. '/' .. colors.light
  if groups[key] then return groups[key] end
  local name = table.remove(free)
  if not name then
    serial = serial + 1
    name = 'NagiMark' .. serial
  end
  api.nvim_set_hl(0, name, { sp = colors[vim.o.background] })
  local group = { name = name, key = key, colors = colors, users = 0 }
  groups[key] = group
  return group
end

local function release(group)
  group.users = group.users - 1
  if group ~= default and group.users == 0 then
    groups[group.key] = nil
    free[#free + 1] = group.name
  end
end

local provider = {
  on_win = function(_, _, buf) return buffers[buf] ~= nil end,
  on_range = function(_, _, buf, first, col, last, finish)
    local state = buffers[buf]
    local stop = math.min(api.nvim_buf_line_count(buf), last + (finish > 0 and 1 or 0))
    if not state or first >= stop then return end
    -- Bound work even on very long lines. Keep enough context for a word
    -- crossing either edge plus one UTF-8 character to check its boundary.
    local offset = math.max(0, col - state.padding)
    local end_col = last < stop and finish + state.padding or -1
    local lines = api.nvim_buf_get_text(buf, first, offset, stop - 1, end_col, {})
    -- Vim patterns resolve word boundaries with the current 'iskeyword'.
    local function matches()
      return vim.fn.matchstrlist(lines, state.pattern)
    end
    local hits = buf == api.nvim_get_current_buf() and matches() or api.nvim_buf_call(buf, matches)
    for _, hit in ipairs(hits) do
      local row = first + hit.idx
      local start = hit.byteidx + (hit.idx == 0 and offset or 0)
      local stop_col = start + #hit.text
      if (row > first or stop_col > col) and (row < last or start < finish) then
        api.nvim_buf_set_extmark(buf, ns, row, start, {
          end_col = stop_col, hl_group = state.words[hit.text].name, priority = 1, ephemeral = true,
        })
      end
    end
  end,
}

local function forget(buf)
  if not buffers[buf] then return end
  for _, group in pairs(buffers[buf].words) do release(group) end
  buffers[buf] = nil
  if not next(buffers) then api.nvim_set_decoration_provider(ns, {}) end
end

local function buffer(buf)
  if buf == nil or buf == 0 then return api.nvim_get_current_buf() end
  assert(api.nvim_buf_is_loaded(buf), 'expected a loaded buffer')
  return buf
end

local function rebuild(state, word, enabled)
  local words = state and vim.tbl_extend('force', {}, state.words) or {}
  words[word] = enabled or nil
  if not next(words) then return end
  local alternatives, longest = {}, 0
  for value in pairs(words) do
    longest = math.max(longest, #value)
    alternatives[#alternatives + 1] = vim.fn.escape(value, [[\]])
  end
  local pattern = [[\C\V\<\(]] .. table.concat(alternatives, [[\|]]) .. [[\)\>]]
  vim.regex(pattern) -- Validate before replacing a working set.
  return { words = words, pattern = pattern, padding = longest + 4 }
end

local function update(buf, word, enabled, color)
  local state = buffers[buf]
  local old = state and state.words[word]
  if enabled then
    if old and color == nil then return end
    assert(type(word) == 'string' and word ~= '' and api.nvim_buf_call(buf, function()
      return vim.fn.match(word, [[^\k\+$]]) == 0
    end), 'expected a single keyword')
  elseif not old then return end
  -- A color change leaves the search pattern and other words intact.
  if not old or not enabled then
    state = rebuild(state, word, enabled)
    if not state then return mark.clear(buf) end
  end
  local group = enabled and group_for(color) or nil
  if old == group then return end
  if old then release(old) end
  if group then group.users = group.users + 1 end
  state.words[word] = group
  if not next(buffers) then api.nvim_set_decoration_provider(ns, provider) end
  buffers[buf] = state
  api.nvim__redraw({ buf = buf, valid = false, flush = false })
end

function mark.add(word, opts)
  if type(opts) ~= 'table' then opts = { buf = opts } end
  update(buffer(opts.buf), word, true, opts.color)
end

function mark.remove(word, buf) update(buffer(buf), word, false) end

function mark.clear(buf)
  buf = buffer(buf)
  if not buffers[buf] then return end
  forget(buf)
  api.nvim__redraw({ buf = buf, valid = false, flush = false })
end

function mark.toggle(word, opts)
  if type(word) == 'table' then opts, word = word, nil end
  opts = opts or {}
  local buf = buffer(opts.buf)
  if word == nil then
    assert(buf == api.nvim_get_current_buf(), 'expected a word for a different buffer')
    -- <cword> alone can search ahead from whitespace or punctuation.
    local col = api.nvim_win_get_cursor(0)[2]
    if vim.fn.match(api.nvim_get_current_line(), [[\k]], col) ~= col then return end
    word = vim.fn.expand('<cword>')
  end
  update(buf, word, not (buffers[buf] and buffers[buf].words[word]), opts.color)
end

highlight()
api.nvim_create_autocmd('BufUnload', { callback = function(ev) forget(ev.buf) end })
api.nvim_create_autocmd({ 'VimEnter', 'ColorScheme' }, { callback = highlight })
api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = highlight })
api.nvim_create_user_command('NagiMark', function(opts) mark.toggle(opts.fargs[1]) end,
  { nargs = '?', desc = 'Toggle boxes around a word in this buffer (default: word under cursor)' })
api.nvim_create_user_command('NagiMarkClear', function() mark.clear() end,
  { desc = 'Clear all word boxes in this buffer' })

return mark
