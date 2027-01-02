local api = vim.api
local preview = require('nagi.preview')
local Media = {}
Media.__index = Media
local size_ns = api.nvim_create_namespace('nagi.markdown.size')
local images = { image = true, html = true, svg = true }

-- Track each occurrence across edits and scrolling. Different splits and
-- identical diagrams can have independent widths.
function Media.resize(item, state, width)
  local view, size = item.view, item.size
  if width == nil then
    if not size then return false end
    api.nvim_buf_del_extmark(view.buf, size_ns, size.id)
    state.sizes[size.id], item.size = nil, nil
  else
    width = math.max(1, math.min(width, view.width * view.cell_width))
    if size and size.width == width then return false end
    if not size then
      local col = item.col or 0
      local id = api.nvim_buf_set_extmark(view.buf, size_ns, item.first, col, {
        end_row = item.inline and item.first or item.first + 1, end_col = item.inline and col + 1 or 0,
        invalidate = true, undo_restore = false,
      })
      size = { id = id, win = view.win, kind = item.kind }
      state.sizes[id], item.size = size, size
    end
    size.width = width
  end
  return true
end

function Media.clear_sizes(buf, state, win)
  for id, size in pairs(state.sizes) do
    if not win or size.win == win then
      api.nvim_buf_del_extmark(buf, size_ns, id)
      state.sizes[id] = nil
    end
  end
end

-- HTML can grow taller as the text column narrows. Use the same scrollable
-- layout as diagrams sized to match the editor font.
local function spread_rows(item)
  return item.kind == 'html' or item.label_size
end

function Media.measure(item)
  local view = item.view
  local width = item.size and item.size.width
  if not width and item.label_size then
    -- The original SVG width and label size share the same coordinate system.
    width = item.width * view.points / item.label_size
  end
  if width ~= item.requested_width then
    item.requested_width = width
    vim.rpcnotify(1, 'nagi_preview_width', item.id, width or 0)
  end

  local lines = item.last - item.first + 1
  item.rows = nil
  if images[item.kind] or width then
    local limit
    if spread_rows(item) then
      -- Bound the number of slices and keep each group reachable by scrolling.
      if item.hide_fences then lines = lines - 2 end
      limit = math.min(1024, lines * view.height)
    else
      -- A diagram may already occupy 24 rows in a short split.
      limit = item.inline and 1 or math.max(view.height, lines, item.kind == 'image' and 1 or 24)
    end
    item.columns, item.rows = view:fit_image(item, view.width, limit)
    item.columns = math.max(#tostring(item.id), item.columns)
  elseif item.inline then
    item.columns = math.max(#tostring(item.id), math.min(80, math.ceil(2 * item.width / item.height)))
  elseif item.kind == 'mermaid' then
    item.columns = 80
  else
    item.columns = math.max(8, math.min(80, math.ceil(item.width / 9)))
  end
  if item.rows and not item.inline then
    item.rows = math.max(item.rows, lines)
    if item.rows > 1 then
      item.columns = math.max(item.columns, #('%d:%d:%d'):format(item.id, item.rows - 1, item.rows))
    end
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

local function dimensions(item)
  local columns = math.max(1, math.min(item.view.width, item.columns))
  local rows = item.rows or item.inline and 1
    or math.max(
      item.last - item.first + 1,
      math.min(24, math.ceil(item.height / 20 * math.min(1, columns * 10 / item.width)))
    )
  return columns, rows
end

-- Match drawPreview's aspect fit. A five-row diagram can be much narrower
-- than the 80 columns reserved by the default overlay.
function Media.width(item)
  local view = item.view
  local columns, rows = dimensions(item)
  if item.kind == 'html' then return math.min(columns * view.cell_width, item.requested_width or item.width) end
  if item.table_slice then columns, rows = #item.table_slice[1], item.table_rows end
  local width = math.min(columns * view.cell_width, rows * view.cell_height * item.width / item.height)
  if item.requested_width then return math.min(width, item.requested_width) end
  if images[item.kind] then
    return math.min(width, item.width, item.pixels or item.width)
  end
  return width
end

-- A newly decoded block has no previous marks to clear. Other blocks may
-- already cover hundreds of rows and can remain in place.
function Media.display(view, editing, added)
  local buf = view.buf
  local width, previews = view.width, view.media
  if view.displayed and not added then
    api.nvim_buf_clear_namespace(buf, previews, 0, -1)
  end
  view.displayed = #view.blocks > 0
  for _, item in ipairs(added and { added } or view.blocks) do
    if visible(item, editing) and not item.table_continuation
      and not (view.projected and view.projected.row == item.first) then
      local columns, rows = dimensions(item)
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
        local first, last = item.first, item.last
        if item.hide_fences then
          -- The host may already conceal either fence. Anchor every slice
          -- to the body so a Markdown highlighter cannot cut off the image.
          for _, row in ipairs({ first, last }) do
            api.nvim_buf_set_extmark(buf, previews, row, 0, { conceal_lines = '' })
          end
          first, last = first + 1, last - 1
        end
        -- Keep Neovim's mouse hit testing on short diagram lines. A host
        -- supplying its own snapshot need not know about source concealment.
        local selectable = item.selectable and not item.label_size
          and api.nvim_buf_get_lines(buf, first, last + 1, false)
        local offset = 0
        for line = first, last do
          local stop = line == last and rows or offset + 1
          if spread_rows(item) then
            -- A cursor cannot land on virtual rows. Spread slices across
            -- the body so each source line anchors at most one windowful.
            stop = math.floor(rows * (line - first + 1) / (last - first + 1))
          end
          local extra = {}
          for index = offset + 1, stop - 1 do
            extra[#extra + 1] = slice(index)
          end
          local overlay = slice(offset)
          offset = stop
          if padding then
            overlay[2] = padding
          end
          local opts = {
            virt_text = overlay,
            virt_text_pos = 'overlay',
            virt_lines = extra,
            priority = 65535,
          }
          -- An overlay covers only the first screen row. Hide any line
          -- that could wrap, even if the window currently uses nowrap.
          local text = selectable and selectable[line - first + 1]
          if not text or text:find('\t') or vim.fn.strdisplaywidth(text) >= width then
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
  local sizes = {}
  for id, size in pairs(state.sizes) do
    if size.win == view.win then
      local row, col = unpack(api.nvim_buf_get_extmark_by_id(view.buf, size_ns, id, {}))
      if row then
        sizes[row] = sizes[row] or {}
        sizes[row][col] = size
      else
        state.sizes[id] = nil
      end
    end
  end
  return setmetatable({
    view = view, reuse = reuse, blocks = {}, ready = ready,
    sizes = sizes, embedded = state.inline ~= nil,
    dark = state.dark, bg = state.bg, editing = view.editing,
  }, Media)
end

function Media:add(kind, source, first, last, col, stop, pixels, fenced)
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
  item.table_slice, item.table_rows = nil, nil
  item.table_continuation = nil
  item.inline = col ~= nil
  item.hide_fences = self.embedded and fenced
  item.selectable = not self.embedded and not images[kind]
  local size = self.sizes[first] and self.sizes[first][col or 0]
  item.size = size and size.kind == kind and size or nil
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
    -- A chat message cannot request files from the user's machine.
    if self.embedded or not path then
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
