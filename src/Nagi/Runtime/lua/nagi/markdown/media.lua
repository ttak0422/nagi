local api = vim.api
local preview = require('nagi.preview')
local Media = {}
Media.__index = Media

function Media.measure(item)
  local view = item.view
  if item.kind == 'image' then
    item.columns, item.rows = view:fit_image(item, view.width, item.inline and 1 or view.height)
    item.columns = math.max(#tostring(item.id), item.columns)
  elseif item.inline then
    item.columns = math.max(#tostring(item.id), math.min(80, math.ceil(2 * item.width / item.height)))
  elseif item.kind ~= 'mermaid' then
    item.columns = math.max(8, math.min(80, math.ceil(item.width / 9)))
  end
end

local function visible(item, editing)
  return item.width
    and item.table_row ~= 'editing'
    and not (editing and editing >= item.first and editing <= item.last)
end

-- Blocks include both fence rows. Inline spans use half-open byte ranges,
-- even when the table layout draws them on a continuation line.
function Media.at(view, row, col, editing)
  for _, item in ipairs(view.blocks) do
    if row >= item.first and row <= item.last
      and (not item.inline or (col >= item.col and col < item.stop))
      and visible(item, editing)
    then
      return item
    end
  end
end

function Media.display(view, editing)
  local buf = view.buf
  local width, previews = view.width, view.media
  if view.displayed then
    api.nvim_buf_clear_namespace(buf, previews, 0, -1)
  end
  view.displayed = #view.blocks > 0
  for _, item in ipairs(view.blocks) do
    if visible(item, editing) and not item.table_continuation then
      local columns = math.max(1, math.min(width, item.columns))
      local rows = item.rows or item.inline and 1
        or math.max(
          item.last - item.first + 1,
          math.min(24, math.ceil(item.height / 20 * math.min(1, columns * 10 / item.width)))
        )
      local function slice(index)
        local key = (item.inline or rows == 1) and tostring(item.id) or ('%d:%d:%d'):format(item.id, index, rows)
        return { { key .. string.rep(' ', math.max(0, columns - #key)), 'NagiPreview' } }
      end
      if item.inline then
        api.nvim_buf_set_extmark(buf, previews, item.first, item.col, {
          end_col = item.stop,
          conceal = '',
          virt_text = item.table_slice and { item.table_slice } or slice(0),
          virt_text_pos = 'inline',
          priority = 65535,
        })
      else
        -- Cover trailing annotations without changing the width of the image.
        local padding = width > columns and { string.rep(' ', width - columns), 'Normal' }
        for line = item.first, item.last do
          local extra = {}
          if line == item.last then
            for index = line - item.first + 1, rows - 1 do
              extra[#extra + 1] = slice(index)
            end
          end
          local overlay = slice(line - item.first)
          if padding then
            overlay[2] = padding
          end
          local opts = {
            virt_text = overlay,
            virt_text_pos = 'overlay',
            virt_lines = extra,
            priority = 65535,
          }
          -- An overlay alone lets long alt text wrap between image slices.
          if item.kind == 'image' then
            opts.end_row, opts.conceal = line + 1, ''
          end
          api.nvim_buf_set_extmark(buf, previews, line, 0, opts)
        end
      end
    end
  end
end

-- Relative links always belong to the document. A leading slash selects
-- the workspace root, or the filesystem root outside a workspace.
local function image_resolver(buf)
  local name = api.nvim_buf_get_name(buf)
  local dir = name == '' and vim.fn.getcwd() or vim.fs.dirname(name)
  local root
  return function(path)
    if path:sub(1, 1) ~= '/' then
      path = vim.fs.joinpath(dir, path)
    elseif name ~= '' then
      if root == nil then
        root = vim.fs.root(dir, { { '.track', '.obsidian', '.git' } }) or false
      end
      if root then
        path = vim.fs.joinpath(root, path:sub(2))
      end
    end
    return vim.fs.normalize(path, { expand_env = false })
  end
end

function Media.new(view, state, ready)
  local old = view.blocks
  -- Match existing previews by content even when lines move.
  local reuse = {}
  for index = #old, 1, -1 do
    local prev = old[index]
    local bucket = reuse[prev.source] or {}
    bucket[#bucket + 1] = prev
    reuse[prev.source] = bucket
  end
  return setmetatable({
    view = view, reuse = reuse, blocks = {}, ready = ready,
    dark = state.dark, bg = state.bg, editing = state.editing,
  }, Media)
end

function Media:add(kind, source, first, last, col, stop, pixels)
  local view, blocks, editing = self.view, self.blocks, self.editing
  if last < view.first or first >= view.stop or #blocks >= 64 or #source > 32768 or source == '' then
    return
  end
  local item
  local bucket = self.reuse[source]
  for i = bucket and #bucket or 0, 1, -1 do
    local prev = bucket[i]
    if
      prev.kind == kind
      and prev.pixels == pixels
      and prev.inline == (col ~= nil)
      and (kind == 'image' or (prev.dark == self.dark and prev.bg == self.bg))
    then
      item = table.remove(bucket, i)
      break
    end
  end
  if not item then
    if editing and editing >= first and editing <= last then
      return
    end
    item = { buf = view.buf, view = view, kind = kind, source = source, dark = self.dark, bg = self.bg, columns = 80 }
    item.pixels = pixels
    preview.enqueue(item, self.ready)
  end
  item.first, item.last, item.col, item.stop = first, last, col, stop
  item.table_slice = nil
  item.table_continuation = nil
  item.inline = col ~= nil
  if item.width then Media.measure(item) end
  blocks[#blocks + 1] = item
  return item
end

-- A width attribute follows the image node. Consume only the supported
-- form so malformed attributes and unrelated text stay visible.
local function image_width(text, tail)
  local value, after = tail:match('^{%s*width%s*=%s*(%d+)%s*}()')
  local pixels = tonumber(value)
  if pixels and pixels > 0 and pixels <= 2147483647 then
    return pixels, after - 1
  end
  -- Older documents store the width in the image description.
  pixels = tonumber(text:match('^!%[[^%]]*|(%d+)%]') or text:match('^!%[(%d+)%]'))
  if pixels and (pixels < 1 or pixels > 2147483647) then pixels = nil end
  return pixels, 0
end

-- A link whose only visible content is an image can occupy the whole line.
-- Keep the image's own range for inline replacements and table cells.
local function standalone(node, row, col, last, stop, line, ending)
  local label = node:parent()
  if node:type() == 'image' and label:type() == 'link_text' then
    local link = label:parent()
    local first, left, final, right = link:range()
    if link:type() ~= 'inline_link' or first ~= row or final ~= last then return false end
    local _, start, _, finish = label:range()
    if line:sub(start + 1, col):find('%S') or ending:sub(stop + 1, finish):find('%S') then return false end
    col, stop = left, right
  end
  return not line:sub(1, col):find('%S') and not ending:sub(stop + 1):find('%S')
end

function Media:inline(node, text, row, col, last, stop, path)
  local buf = self.view.buf
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  local ending = row == last and line or api.nvim_buf_get_lines(buf, last, last + 1, false)[1]
  local pixels
  if node:type() == 'image' then
    local extra
    pixels, extra = image_width(text, ending:sub(stop + 1))
    stop = stop + extra
  end
  local block = standalone(node, row, col, last, stop, line, ending)
  if node:type() == 'image' then
    if not path then
      return
    end
    path = path:gsub('^<(.*)>$', '%1')
    if path:lower():match('^https://') then
      if vim.env.NAGI_REMOTE_IMAGES ~= '1' then
        return
      end
    elseif path:match('^%a[%w+.-]*:') or path:match('^//') then
      return
    else
      path = vim.uri_decode(path)
      if path:find('%z') then
        return
      end
      self.resolve = self.resolve or image_resolver(buf)
      path = self.resolve(path)
    end
    if block then
      return self:add('image', path, row, last, nil, nil, pixels)
    elseif row == last then
      return self:add('image', path, row, last, col, stop, pixels)
    end
  elseif text:sub(1, 2) == '$$' and block then
    self:add('math', vim.trim(text:sub(3, -3)), row, last)
  elseif row == last then
    return self:add('inline', text:gsub('^%$%$?', ''):gsub('%$%$?$', ''), row, last, col, stop)
  end
end

function Media:finish()
  for _, bucket in pairs(self.reuse) do
    for _, item in ipairs(bucket) do
      preview.release(item)
    end
  end
  self.view.blocks = self.blocks
  Media.display(self.view, self.editing)
end

return Media
