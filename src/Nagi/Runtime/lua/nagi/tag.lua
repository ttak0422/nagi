local api = vim.api
local ns = api.nvim_create_namespace('nagi.tag')
local tags, free, serial = {}, {}, 0

local function highlight(tag)
  api.nvim_set_hl(0, tag.group, { fg = tag.fg, bg = tag.bg, bold = true })
end

local function release(id)
  tags[id] = nil
  free[#free + 1] = id
end

local function allocate(buf, opts)
  if buf == 0 then buf = api.nvim_get_current_buf() end
  assert(api.nvim_buf_is_loaded(buf), 'expected a loaded buffer')
  local text, padding, radius = opts.text, opts.padding or 1, opts.radius or 3
  assert(type(text) == 'string' and text:find('%S') and not text:find('%c'), 'expected a single line label')
  assert(type(padding) == 'number' and padding % 1 == 0 and padding >= 0 and padding <= 64, 'invalid padding')
  assert(type(radius) == 'number' and radius % 1 == 0 and radius >= 0 and radius <= 31, 'invalid radius')
  assert(opts.on_click == nil or type(opts.on_click) == 'function', 'expected a callback')
  local id = table.remove(free)
  if not id then
    assert(serial < 65535, 'too many tags')
    serial = serial + 1
    id = serial
  end
  -- The highlight name travels with the cells through ext_hlstate.
  local key = id * 128 + radius + (opts.background and 0 or 32) + (opts.on_click and 64 or 0)
  local tag = { buf = buf, group = 'NagiTag' .. key, fg = opts.foreground or 'fg',
    bg = opts.background, click = opts.on_click }
  local space = (' '):rep(padding)
  local ok, err = pcall(highlight, tag)
  if not ok then release(id); error(err, 2) end
  tags[id] = tag
  local function remove()
    if tags[id] ~= tag then return end
    if tag.mark and api.nvim_buf_is_loaded(buf) then api.nvim_buf_del_extmark(buf, ns, tag.mark) end
    release(id)
  end
  return { space .. text .. space, tag.group }, remove, tag
end

-- Use in virt_lines or virt_text. Remove the owning extmark before releasing
-- the chunk. A click supplies only the buffer, since the caller owns placement.
function nagi.tag_chunk(opts)
  local chunk, remove = allocate(opts.buf or 0, opts)
  return chunk, remove
end

-- Inline by default. EOL labels follow space reserved by Markdown headings.
-- Set right_gravity=false at (0, 0) to keep a label on the first line across edits.
function nagi.tag(buf, row, col, opts)
  local pos = opts.virt_text_pos or 'inline'
  assert(pos == 'inline' or pos == 'eol', 'expected inline or eol')
  local chunk, remove, tag = allocate(buf, opts)
  local ok, mark = pcall(api.nvim_buf_set_extmark, buf, ns, row, col, {
    virt_text = { chunk }, virt_text_pos = pos, right_gravity = opts.right_gravity,
  })
  if not ok then remove(); error(mark, 2) end
  tag.mark = mark
  return remove
end

function nagi._click_tag(id)
  local tag = tags[id]
  if not tag or not tag.click then return end
  if not tag.mark then return tag.click(tag.buf) end
  local pos = api.nvim_buf_get_extmark_by_id(tag.buf, ns, tag.mark, {})
  if pos[1] then tag.click(tag.buf, pos[1], pos[2]) end
end

api.nvim_create_autocmd('BufUnload', { callback = function(ev)
  -- :edit can retain extmarks after their tag IDs have been released.
  for id, tag in pairs(tags) do
    if tag.buf == ev.buf then
      if tag.mark then api.nvim_buf_del_extmark(ev.buf, ns, tag.mark) end
      release(id)
    end
  end
end })
api.nvim_create_autocmd('ColorScheme', { callback = function()
  for _, tag in pairs(tags) do highlight(tag) end
end })
