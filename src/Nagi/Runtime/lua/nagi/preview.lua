-- The offscreen renderer accepts one request at a time across all buffers.
local api = vim.api
local M = {}
local pending, active, serial = {}, nil, 0
local probing
local live, blocked = {}, false

-- Markdown and nagi.svg share 64 slots. Reserve one for an in-flight
-- render even if its window has since been closed.
local function available(tab)
  local capacity = active and 63 or 64
  local free = capacity - vim.tbl_count(live)
  if free > 0 then return free end
  local oldest
  for item in pairs(live) do
    local view = item.view
    if view and view.tab ~= tab and (not oldest or view.last_used < oldest.last_used) then
      oldest = view
    end
  end
  if not oldest then return 0 end
  oldest:clear()
  return capacity - vim.tbl_count(live)
end

-- Probe visible diagrams in one round trip. A single request normally uses
-- the renderer's own cache lookup, unless it would wait behind another tab.
local cacheable = { mermaid = true, math = true, inline = true }
local function lookup(tab, first, free)
  local minimum = active and 1 or 2
  if free < minimum or #pending - first + 1 < minimum then return false end
  local requests, items = {}, {}
  for i = first, #pending do
    local item = pending[i]
    if item.view and item.view.tab == tab and cacheable[item.kind]
      and not item.removed and not item.width and not item.checked then
      requests[#requests + 1] = { item.id, item.source, item.dark, item.bg, item.kind }
      items[item.id] = item
      if #requests == free then break end
    end
  end
  if #requests < minimum then return false end
  probing = items
  for _, item in pairs(items) do item.checked = true end
  vim.rpcnotify(1, 'nagi_preview_cache', unpack(requests))
  return true
end

function M.pump()
  if probing or #pending == 0 then return end
  local tab = api.nvim_get_current_tabpage()
  -- Leave unfinished work in the queue until its tab becomes visible again.
  local i = 1
  while i <= #pending do
    local item = pending[i]
    if item.removed or item.width then
      table.remove(pending, i)
    elseif not item.view or item.view.tab == tab then
      break
    else
      i = i + 1
    end
  end
  if i > #pending then return end
  local free = available(tab)
  if free == 0 then
    blocked = true
    return
  end
  if lookup(tab, i, free) or active then return end
  local item = table.remove(pending, i)
  active = item
  vim.rpcnotify(1, 'nagi_preview', item.id, item.source, item.dark, item.bg, item.kind, item.pixels or 0)
end

function M.release(item)
  item.removed = true
  if item.width then
    live[item] = nil
    vim.rpcnotify(1, 'nagi_preview_release', item.id)
    if blocked then
      blocked = false
      vim.schedule(M.pump)
    end
  end
end

-- A host can supply the checked, self-contained document behind a snapshot.
-- Keep the image and its extmarks authoritative for layout and lifetime.
function M.attach_html(item, html, width)
  if not live[item] or item.kind ~= 'image' or item.attached
    or type(html) ~= 'string' or #html == 0 or #html > 160 * 1024 or html:find('%z')
    or type(width) ~= 'number' or width % 1 ~= 0 or width < 1 or width > 4096 then
    return false
  end
  vim.rpcnotify(1, 'nagi_preview_html', item.id, html, width)
  item.attached = true
  return true
end

function M.enqueue(item, ready)
  if not item.id then
    serial = serial + 1
    item.id = serial
  end
  item.ready = ready
  pending[#pending + 1] = item
end

local function complete(item, width, height, label_size, reflow)
  if item.removed then
    if width > 0 then vim.rpcnotify(1, 'nagi_preview_release', item.id) end
  elseif width > 0 then
    live[item] = true
    item.width, item.height = width, height
    if label_size and label_size > 0 then item.label_size = label_size end
    item.ready(item, false, reflow)
  elseif item.failed then
    item.failed()
  end
end

function nagi._preview_cached(hits)
  if not probing then return end
  local reflow = {}
  for _, hit in ipairs(hits) do
    local item = probing[hit[1]]
    if item then complete(item, hit[2], hit[3], hit[4], reflow) end
  end
  for buf, update in pairs(reflow) do update(buf) end
  probing = nil
  M.pump()
end

function nagi._preview_ready(id, width, height, label_size)
  local item = active
  if not item or item.id ~= id then return end
  active = nil
  complete(item, width, height, label_size)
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
