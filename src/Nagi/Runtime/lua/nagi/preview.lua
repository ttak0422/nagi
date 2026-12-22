-- The offscreen renderer accepts one request at a time across all buffers.
local api = vim.api
local M = {}
local pending, active, serial = {}, nil, 0

function M.pump()
  if active then return end
  while #pending > 0 do
    local item = table.remove(pending, 1)
    if not item.removed then
      active = item
      vim.rpcnotify(1, 'nagi_preview', item.id, item.source, item.dark, item.bg, item.kind, item.pixels or 0)
      return
    end
  end
end

function M.release(item)
  item.removed = true
  if item.width then vim.rpcnotify(1, 'nagi_preview_release', item.id) end
end

function M.enqueue(item, ready)
  if not item.id then
    serial = serial + 1
    item.id = serial
  end
  item.ready = ready
  pending[#pending + 1] = item
end

function nagi._preview_ready(id, width, height, label_size)
  local item = active
  if not item or item.id ~= id then return end
  active = nil
  if item.removed then
    if width > 0 then vim.rpcnotify(1, 'nagi_preview_release', id) end
  elseif width > 0 then
    item.width, item.height = width, height
    if label_size and label_size > 0 then item.label_size = label_size end
    item.ready(item)
  elseif item.failed then
    item.failed()
  end
  M.pump()
end

local ns = api.nvim_create_namespace('nagi.svg')
local images = {}

-- Use separate highlight groups so adjacent images stay distinct in the grid.
local function highlight(item)
  api.nvim_set_hl(0, item.group, { nocombine = true })
end

local function display(item)
  local pos = api.nvim_buf_get_extmark_by_id(item.buf, ns, item.mark, {})
  if not pos[1] then return item.failed() end
  highlight(item)
  local width = item.columns or math.min(80, math.ceil(2 * item.width / item.height))
  api.nvim_buf_set_extmark(item.buf, ns, pos[1], pos[2], {
    id = item.mark, virt_text_pos = item.position,
    virt_text = { { (' '):rep(width), item.group } },
  })
end

function nagi.svg(buf, row, col, opts)
  if buf == 0 then buf = api.nvim_get_current_buf() end
  local source, width = opts.source, opts.width
  assert(type(source) == 'string' and #source <= 32768 and source:find('<svg'), 'expected SVG up to 32 KiB')
  assert(not width or (type(width) == 'number' and width % 1 == 0 and width >= 1 and width <= 256), 'invalid width')
  assert(opts.height == nil or opts.height == 1, 'inline SVG occupies one row')
  local pos = opts.virt_text_pos or 'inline'
  assert(pos == 'inline' or pos == 'eol', 'expected inline or eol')
  local item = { buf = buf, source = source, kind = 'svg', dark = false, bg = 0, columns = width, position = pos }
  -- Bound the number of highlight names. Reserve high tokens for inline SVGs.
  local slot = 1
  while images[slot] do slot = slot + 1 end
  assert(slot <= 64, 'too many inline SVGs')
  item.id = 100000000 + slot
  item.mark = api.nvim_buf_set_extmark(buf, ns, row, col, {})
  M.enqueue(item, display)
  item.group = 'NagiSvg' .. slot
  images[slot] = item
  local function remove()
    if item.removed then return end
    images[slot] = nil
    M.release(item)
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_del_extmark(buf, ns, item.mark) end
  end
  item.failed = remove
  M.pump()
  return remove
end

api.nvim_create_autocmd('BufUnload', { callback = function(ev)
  for _, item in pairs(images) do
    if item.buf == ev.buf then item.failed() end
  end
end })
api.nvim_create_autocmd('ColorScheme', { callback = function()
  for _, item in pairs(images) do
    if item.width then highlight(item) end
  end
end })

return M
