local api = vim.api
local split = require('nagi.split')
local palette = require('nagi.color')
local ns = api.nvim_create_namespace('nagi.annotations')
local annotations = {}
local groups, free, serial = {}, {}, 0
local default = { dark = 0xffbb57, light = 0xa45400 }

-- A terminal-only attribute makes the range visible in ext_hlstate without
-- changing any RGB attributes (including the special color of a word box).
local function highlight(slot)
  local name = 'NagiAnchor' .. slot
  api.nvim_set_hl(0, name, { ctermfg = 0 })
  return name
end

local function stamp(buf)
  local name = api.nvim_buf_get_name(buf)
  local f = vim.uv.fs_stat(name)
  if f then return { name, f.dev, f.ino, f.size, f.mtime.sec, f.mtime.nsec } end
end

local function index(n)
  return type(n) == 'number' and n >= 0 and n % 1 == 0
end

local function boundary(line, col)
  local b = line:byte(col + 1)
  return not b or b < 0x80 or b >= 0xc0
end

local function endpoint(p, ranges)
  if type(p) == 'string' then p = ranges and ranges[p] end
  assert(type(p) == 'table', 'expected an arrow endpoint')
  local buf = p.buf
  if buf == nil or buf == 0 then buf = api.nvim_get_current_buf() end
  assert(index(buf) and api.nvim_buf_is_loaded(buf), 'expected a loaded buffer')
  local kind = p.kind or 'text'
  local anchor = { buf = buf }
  if kind == 'text' then
    assert(not split.get(buf, 'image') and not split.get(buf, 'pdf') and not split.get(buf, 'web'),
      'expected a text buffer')
    if p.win then
      assert(api.nvim_win_get_buf(p.win) == buf, 'window does not show this buffer')
      anchor.win = p.win == 0 and api.nvim_get_current_win() or p.win
    end
  else
    assert(kind == 'image' or kind == 'pdf', 'expected a text, image or pdf endpoint')
    local page = assert(split.get(buf, kind), 'expected a matching native view')
    anchor.file = page.file and stamp(buf) or nil
    if kind == 'image' then
      assert(type(p.u) == 'number' and p.u >= 0 and p.u <= 1
         and type(p.v) == 'number' and p.v >= 0 and p.v <= 1, 'expected image coordinates in [0, 1]')
      anchor.data = { 2, page.token, p.u, p.v }
      return anchor
    end
    assert(page.ready, 'PDF text is not ready')
  end

  local r = p.range
  assert(type(r) == 'table' and #r == 4 and index(r[1]) and r[1] == r[3]
    and index(r[2]) and index(r[4]) and r[2] < r[4], 'expected a non-empty single-line range')
  local row, start, finish = r[1], r[2], r[4]
  local line = api.nvim_buf_get_lines(buf, row, row + 1, true)[1]
  assert(line and finish <= #line and boundary(line, start) and boundary(line, finish),
    'expected UTF-8 byte boundaries within the line')
  if kind == 'pdf' then
    anchor.data = { 3, split.get(buf, kind).token, row,
      vim.str_utfindex(line, 'utf-16', start), vim.str_utfindex(line, 'utf-16', finish) }
  else
    anchor.range = { row, start, finish }
  end
  return anchor
end

local function attach(p)
  if not p or not p.range then return end
  local slot = table.remove(free)
  if not slot then
    serial = serial + 1
    slot = serial
  end
  p.data = { 1, slot, p.win or 0 }
  local row, start, finish = unpack(p.range)
  p.mark = api.nvim_buf_set_extmark(p.buf, ns, row, start, {
    end_col = finish, hl_group = highlight(slot), priority = 1, invalidate = true,
  })
end

local function release(p)
  if not p or not p.range or not p.data then return end
  if p.mark and api.nvim_buf_is_loaded(p.buf) then api.nvim_buf_del_extmark(p.buf, ns, p.mark) end
  free[#free + 1] = p.data[2]
end

local function remove(arrows)
  for _, edge in ipairs(arrows) do
    release(edge.from)
    release(edge.to)
  end
end

local function publish()
  local items = {}
  -- Earlier labels get first choice of position. Keep that order stable.
  for _, arrows in vim.spairs(groups) do
    for _, edge in ipairs(arrows) do
      items[#items + 1] = { edge.from and edge.from.data or {}, edge.to.data,
        edge.colors[vim.o.background], edge.label }
    end
  end
  vim.rpcnotify(1, 'nagi_arrows', items)
end

function annotations.clear(id)
  if not groups[id] then return end
  remove(groups[id])
  groups[id] = nil
  publish()
end

function annotations.replace(id, opts)
  assert(type(id) == 'string' and id ~= '', 'expected an annotation group name')
  assert(type(opts) == 'table' and vim.islist(opts.arrows), 'expected a list of arrows')
  if #opts.arrows == 0 then return annotations.clear(id) end
  local arrows = {}
  for i, edge in ipairs(opts.arrows) do
    local label = edge.label
    assert(label == nil or (type(label) == 'string' and not label:gsub('\n', ''):find('%c')),
      'expected a label string with optional line breaks')
    arrows[i] = {
      from = edge.from ~= nil and endpoint(edge.from, opts.ranges) or nil,
      to = endpoint(edge.to, opts.ranges),
      colors = edge.color == nil and default or palette(edge.color),
      label = label or '',
    }
  end
  -- Install the whole replacement before relinquishing any live slots.
  local ok, err = pcall(function()
    for _, edge in ipairs(arrows) do
      attach(edge.from)
      attach(edge.to)
    end
  end)
  if not ok then remove(arrows); error(err, 2) end
  if groups[id] then remove(groups[id]) end
  groups[id] = arrows
  publish()
end

api.nvim_create_autocmd({ 'BufUnload', 'BufWipeout' }, { callback = function(ev)
  local function lost(p)
    return p and p.buf == ev.buf and (not p.file or ev.event == 'BufWipeout')
  end
  local changed = false
  for id, arrows in pairs(groups) do
    for i = #arrows, 1, -1 do
      local edge = arrows[i]
      if lost(edge.from) or lost(edge.to) then
        release(edge.from)
        release(edge.to)
        table.remove(arrows, i)
        changed = true
      end
    end
    if #arrows == 0 then groups[id] = nil end
  end
  if changed then publish() end
end })

-- File views unload on hide. Only bind the next load of the same file.
api.nvim_create_autocmd('BufWinEnter', { callback = function(ev)
  if not next(groups) then return end
  local changed = false
  local function rebind(p)
    if not p or not p.file or p.buf ~= ev.buf then return end
    local page = split.get(p.buf, p.data[1] == 2 and 'image' or 'pdf')
    if page and page.token ~= p.data[2] and vim.deep_equal(p.file, stamp(p.buf)) then
      p.data[2] = page.token
      changed = true
    end
  end
  for _, arrows in pairs(groups) do
    for _, edge in ipairs(arrows) do rebind(edge.from); rebind(edge.to) end
  end
  if changed then publish() end
end })

api.nvim_create_autocmd({ 'VimEnter', 'ColorScheme' }, { callback = function()
  for slot = 1, serial do highlight(slot) end
  if next(groups) then publish() end
end })
api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = function()
  if next(groups) then publish() end
end })

return annotations
