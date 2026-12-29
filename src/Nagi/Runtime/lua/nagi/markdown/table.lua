local api = vim.api
local Cell = require('nagi.markdown.table_cell')

-- Clip only the widest columns, keeping short labels at their natural size.
-- Every column needs two margins and room for its widest indivisible item.
local function fit(sizes, minimum, available)
  local function required(cap)
    local total = #sizes + 1
    for i, size in ipairs(sizes) do
      total = total + math.max(minimum[i], math.min(size, cap))
    end
    return total
  end
  if required(0) > available then return end
  local lo, hi = 0, available
  while lo < hi do
    local cap = math.ceil((lo + hi) / 2)
    if required(cap) <= available then
      lo = cap
    else
      hi = cap - 1
    end
  end
  local total = required(lo)
  for i, size in ipairs(sizes) do
    local capped = math.max(minimum[i], math.min(size, lo))
    if capped < size and total < available then
      capped, total = capped + 1, total + 1
    end
    sizes[i] = capped
  end
  return total
end

local function align(space, alignment)
  if alignment == 'center' then return math.floor(space / 2) end
  return alignment == 'right' and space - 1 or 1
end

local function slice(cell, index)
  local key = ('%d:%d:%d'):format(cell.image.id, index, cell.rows)
  return { key .. (' '):rep(cell.ink - #key), 'NagiPreview' }
end

-- All cells share one stack of virtual lines so text and images start together.
local function continuation(view, data, sizes, alignment, height)
  local lines, wrap = {}, { positions = {} }
  local text_rows = 0
  for _, cell in ipairs(data.cells) do
    if cell.lines then text_rows = math.max(text_rows, #cell.lines) end
  end
  for index = text_rows > 0 and 0 or 1, height - 1 do
    local chunks = { { '│', 'NagiTableBorder' } }
    local x = 1
    if index <= text_rows then wrap[index] = {} end
    for i, cell in ipairs(data.cells) do
      local gap = sizes[i]
      local line = cell.lines and cell.lines[index]
      if index == 0 and not cell.rows then line = Cell.first(data, cell) end
      if line then
        local left = index == 0 and cell.left or align(gap - line.ink, alignment[i])
        chunks[#chunks + 1] = { (' '):rep(left), 0 }
        vim.list_extend(chunks, line.chunks)
        for offset, col in pairs(line.bytes) do
          local screen = x + left + offset
          wrap[index][screen] = col
          if index > 0 then wrap.positions[col] = { index = index, x = screen } end
        end
        gap = gap - left - line.ink
      elseif cell.rows and index < cell.rows then
        chunks[#chunks + 1] = { (' '):rep(cell.left), 0 }
        chunks[#chunks + 1] = slice(cell, index)
        gap = gap - cell.left - cell.ink
      end
      chunks[#chunks + 1] = { (' '):rep(gap) .. '│', 'NagiTableBorder' }
      x = x + sizes[i] + 1
    end
    lines[index] = chunks
  end
  if text_rows == 0 then
    view:decorate(data.row, 0, { virt_lines = lines })
  else
    -- h/l can land inside hidden markup or a space consumed by wrapping.
    -- Stay on the preceding glyph in this cell without adding j/k targets.
    for _, cell in ipairs(data.cells) do
      local first = cell.lines and cell.lines[1]
      if first then
        local previous
        for col = first.bytes[0], cell.stop - 1 do
          previous = wrap.positions[col] or previous
          wrap.positions[col] = previous
        end
      end
    end
    wrap.first, lines[0] = lines[0], nil
    wrap.lines, wrap.length, wrap.inline = lines, #data.line, {}
    for _, span in pairs(data.spans) do
      if span.media and not span.moved then wrap.has_media = true end
    end
    view.wraps[data.row] = wrap
  end
end

local function draw(view, data, sizes, alignment, compact)
  local row, margins, height = data.row, {}, 1
  for i, cell in ipairs(data.cells) do
    if cell.image then
      local columns = math.min(sizes[i] - 2 * (compact and 1 or math.max(1, cell.l, cell.r)), cell.preferred)
      local _, rows = view:fit_image(cell.image, columns, view.height)
      if rows > 1 and columns >= #('%d:%d:%d'):format(cell.image.id, rows - 1, rows) then
        cell.ink, cell.rows = columns, rows
        cell.image.table_slice = slice(cell, 0)
        cell.image.table_rows = rows
        height = math.max(height, rows)
      end
    else
      if data.header and cell.first < cell.stop then
        view:decorate(row, cell.first, { end_col = cell.stop, hl_group = 'NagiTableHeader', priority = 80 })
      end
      height = math.max(height, Cell.wrap(view, data, cell, sizes[i] - 2))
    end
    local space = sizes[i] - cell.ink
    local left = align(space, alignment[i])
    if not compact then left = math.max(cell.l, math.min(space - cell.r, left)) end
    cell.left = left
    local right = space - left
    if cell.l > left then
      view:decorate(row, cell.first - cell.l, { end_col = cell.first - left, conceal = '', priority = 211 })
    end
    if cell.r > right then
      view:decorate(row, cell.stop, { end_col = cell.stop + cell.r - right, conceal = '', priority = 211 })
    end
    -- Attach both margins to the shared separator, including at an empty cell.
    margins[i] = (margins[i] or '') .. (' '):rep(left - cell.l)
    margins[i + 1] = (' '):rep(right - cell.r) .. '│'
  end
  data.single = height == 1
  if height > 1 then continuation(view, data, sizes, alignment, height) end
  -- Keep delimiters hidden when a host restarts the highlighter.
  for pos, span in pairs(data.spans) do
    if span.conceal and not span.moved then view:decorate(row, pos, { end_col = span.stop, conceal = span.conceal }) end
  end
  for i, pos in ipairs(data.pipes) do
    local text = margins[i] or ''
    if i == 1 then text = '│' .. text end
    if pos >= 0 and pos < #data.line then
      view:replace(row, pos, pos + 1, text, 'NagiTableBorder')
    else
      view:decorate(row, math.max(pos, 0), { virt_text = { { text, 'NagiTableBorder' } }, virt_text_pos = 'inline' })
    end
  end
end

-- On leaving a continuation, Neovim's native column would include the
-- hidden pipes and markup. Use the same glyph positions on the adjacent row.
local function neighbor(data, sizes)
  if not data or not data.single then return end
  if data.target then return data.target end
  local columns, x = {}, 1
  for i, cell in ipairs(data.cells) do
    for offset, col in pairs(Cell.first(data, cell).bytes) do
      columns[x + cell.left + offset] = col
    end
    x = x + sizes[i] + 1
  end
  data.target = { [0] = columns }
  return data.target
end

-- The row's anonymous children are its separators. Avoid allocating Lua
-- nodes for every cell when all pipes in the source are separators.
local function separators(row, line)
  local pipes = {}
  for offset in line:gmatch('()|') do pipes[#pipes + 1] = offset - 1 end
  if #pipes ~= row:child_count() - row:named_child_count() or row:has_error() then
    -- Escaped pipes belong to the cell. Trust the parser for their positions.
    pipes = {}
    for token in row:iter_children() do
      if token:type() == '|' then pipes[#pipes + 1] = select(2, token:start()) end
    end
  end
  if not pipes[1] then return end
  if line:sub(1, pipes[1]):find('%S') then table.insert(pipes, 1, -1) end
  if line:sub(pipes[#pipes] + 2):find('%S') then pipes[#pipes + 1] = #line end
  return pipes
end

return function(view, node, hidden, images, styles)
  local rows, sizes, alignment, targets, minimum = {}, {}, {}, {}, {}
  local empty = {}
  for child in node:iter_children() do
    local row, col = child:start()
    if col ~= 0 then return end
    local line = api.nvim_buf_get_lines(view.buf, row, row + 1, false)[1]
    local visible = row >= view.first and row < view.stop
    local kind = child:type()
    local pipes = separators(child, line)
    if not pipes then return end
    local cells = visible and {}
    local row_images = images[row]
    local spans = hidden[row]
    -- A tab's width depends on its original column, which changes when cells
    -- wrap. Treat tabs as single spaces in the preview, including in margins.
    if line:find('\t', 1, true) then
      spans = spans or {}
      for offset in line:gmatch('()\t') do
        spans[offset - 1] = { stop = offset, columns = 1, conceal = ' ' }
      end
    end
    local positions = spans and vim.tbl_keys(spans) or empty
    if #positions > 1 then table.sort(positions) end
    for i = 1, #pipes - 1 do
      local first, stop = pipes[i] + 1, pipes[i + 1]
      if kind == 'pipe_table_delimiter_row' then
        local spec = vim.trim(line:sub(first + 1, stop))
        alignment[i] = spec:sub(-1) == ':' and (spec:sub(1, 1) == ':' and 'center' or 'right') or 'left'
      else
        local natural, required, cell = Cell.measure(line, first, stop, spans, positions, visible or row_images)
        sizes[i] = math.max(sizes[i] or 3, natural)
        minimum[i] = math.max(minimum[i] or 3, required)
        if cells then cells[i] = cell end
        local image = row_images and row_images[cell.first]
        if image and image.stop == cell.stop then
          cell.image = image
          cell.preferred = view:fit_image(image, view.width, view.height)
          targets[i] = math.max(targets[i] or 0, cell.preferred + 2 * math.max(1, cell.l, cell.r))
        end
      end
    end
    if visible then
      rows[#rows + 1] = {
        row = row,
        cells = cells,
        pipes = pipes,
        line = line,
        spans = spans or empty,
        positions = positions,
        styles = styles[row] or empty,
        header = kind == 'pipe_table_header',
      }
    end
  end
  if #sizes == 0 then return end
  local total = #sizes + 1
  for _, size in ipairs(sizes) do
    total = total + size
  end
  local compact = total > view.width
  if compact then
    total = fit(sizes, minimum, view.width)
    if not total then return end
  end
  -- Keep text columns intact and share spare columns among image cells.
  while total < view.width do
    local before = total
    for i, size in ipairs(sizes) do
      if total < view.width and targets[i] and size < targets[i] then
        sizes[i], total = size + 1, total + 1
      end
    end
    if total == before then break end
  end
  for _, data in ipairs(rows) do
    view.table_rows[data.row] = #data.cells == 0 and 'rule' or 'cells'
    if #data.cells == 0 then
      -- Inline padding would push the cursor past the entire rule.
      view:decorate(data.row, 0, {
        end_col = #data.line, conceal = '',
        virt_text = { { ('─'):rep(total), 'NagiTableBorder' } }, virt_text_pos = 'overlay', hl_mode = 'combine',
      })
    else
      draw(view, data, sizes, alignment, compact)
    end
  end
  for i, data in ipairs(rows) do
    local wrap = view.wraps[data.row]
    if wrap then
      wrap.neighbors = { [-1] = neighbor(rows[i - 1], sizes), [1] = neighbor(rows[i + 1], sizes) }
    end
  end
end
