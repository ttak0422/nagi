-- Decorations live on the original source ranges. In particular, do not replace
-- table cells with strings: the editor owns their inline highlighting and cursor.
local api = vim.api
local width = vim.fn.strdisplaywidth

-- The first slice replaces the source image. All cells share a single set
-- of continuation lines so adjacent images start at the same vertical position.
local function image_lines(view, data, sizes)
  local height = 1
  local function slice(cell, index)
    local key = ('%d:%d:%d'):format(cell.image.id, index, cell.rows)
    return { key .. (' '):rep(cell[3] - #key), 'NagiPreview' }
  end
  for i, cell in ipairs(data.cells) do
    local image = cell.image
    if image then
      local columns = math.min(sizes[i] - 2 * math.max(1, cell[4], cell[5]), cell.preferred)
      local _, rows = view:fit_image(image, columns, view.height)
      if rows > 1 and columns >= #("%d:%d:%d"):format(image.id, rows - 1, rows) then
        cell[3], cell.rows = columns, rows
        image.table_slice = slice(cell, 0)
        height = math.max(height, rows)
      end
    end
  end
  return height, slice
end

return function(view, node, hidden, images)
  local buf = view.buf
  local targets = {}
  local rows, sizes, alignment = {}, {}, {}
  for child in node:iter_children() do
    local row, col = child:start()
    if col ~= 0 then
      return
    end
    local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
    local cells, pipes = {}, {}
    for token in child:iter_children() do
      if token:type() == '|' then
        pipes[#pipes + 1] = select(2, token:start())
      end
    end
    if not pipes[1] then
      return
    end
    if line:sub(1, pipes[1]):find('%S') then
      table.insert(pipes, 1, -1)
    end
    if line:sub(pipes[#pipes] + 2):find('%S') then
      pipes[#pipes + 1] = #line
    end
    for i = 1, #pipes - 1 do
      local first, stop = pipes[i] + 1, pipes[i + 1]
      local content = line:sub(first + 1, stop)
      local w = width(content)
      for pos, span in pairs(hidden[row] or {}) do
        if first <= pos and pos < stop then
          w = w - width(line:sub(pos + 1, span.stop)) + span.columns
        end
      end
      if child:type() == 'pipe_table_delimiter_row' then
        local spec = vim.trim(content)
        alignment[i] = spec:sub(-1) == ':' and (spec:sub(1, 1) == ':' and 'center' or 'right') or 'left'
      else
        local leading = #content:match('^%s*')
        local trailing = #content:match('%s*$')
        if leading == #content then
          trailing = 0
        end
        local ink = math.max(0, w - leading - trailing)
        sizes[i] = math.max(sizes[i] or 3, ink + 2, ink + 2 * math.max(leading, trailing))
        local cell = { first, stop, ink, leading, trailing }
        cells[i] = cell
        local image = images[row] and images[row][first + leading]
        if image and image.stop == stop - trailing then
          cell.image = image
          cell.preferred = view:fit_image(image, view.width, view.height)
          targets[i] = math.max(targets[i] or 0, cell.preferred + 2 * math.max(1, leading, trailing))
        end
      end
    end
    rows[#rows + 1] = { row = row, cells = cells, pipes = pipes, line = line }
  end
  if #sizes == 0 then
    return
  end
  local total = #sizes + 1
  for _, size in ipairs(sizes) do
    total = total + size
  end
  -- If the aligned table would wrap, retain the compact source columns.
  if total > view.width then
    return
  end
  -- Keep text columns intact and share spare columns among image cells.
  while total < view.width do
    local before = total
    for i, size in ipairs(sizes) do
      if total < view.width and targets[i] and size < targets[i] then
        sizes[i], total = size + 1, total + 1
      end
    end
    if total == before then
      break
    end
  end
  local header = rows[1]
  -- A row-wide background would tint only the first line of an image cell.
  for _, cell in ipairs(header.cells) do
    if not cell.image and cell[1] < cell[2] then
      view:decorate(header.row, cell[1], { end_col = cell[2], hl_group = 'NagiTableHeader', priority = 80 })
    end
  end
  for _, data in ipairs(rows) do
    if data.row >= view.first and data.row < view.stop then
      local row, pipes = data.row, data.pipes
      if #data.cells == 0 then
        view:replace(row, 0, #data.line, ('─'):rep(total), 'WinSeparator')
      else
        -- A host can restart highlighting without the preview's inline query.
        -- Keep the delimiters hidden for exactly the spans measured above.
        for pos, span in pairs(hidden[row] or {}) do
          if span.conceal then
            view:decorate(row, pos, { end_col = span.stop, conceal = span.conceal })
          end
        end
        -- Attach both margins to their shared separator so extmark ordering at
        -- an empty cell or at the same byte cannot move a margin across the pipe.
        local height, slice = image_lines(view, data, sizes)
        local margins = {}
        for i, cell in ipairs(data.cells) do
          local _, _, ink, l, r = unpack(cell)
          local space = sizes[i] - ink
          local left = alignment[i] == 'center' and math.floor(space / 2) or alignment[i] == 'right' and space - 1 or 1
          left = math.max(l, math.min(space - r, left))
          cell.left = left
          margins[i] = (margins[i] or '') .. (' '):rep(left - l)
          margins[i + 1] = (' '):rep(space - left - r) .. '│'
        end
        if height > 1 then
          local lines = {}
          for index = 1, height - 1 do
            local chunks = { { '│', 'WinSeparator' } }
            for i, cell in ipairs(data.cells) do
              local gap = sizes[i]
              if cell.rows and index < cell.rows then
                chunks[#chunks + 1] = { (' '):rep(cell.left), 'Normal' }
                chunks[#chunks + 1] = slice(cell, index)
                gap = gap - cell.left - cell[3]
              end
              chunks[#chunks + 1] = { (' '):rep(gap) .. '│', 'WinSeparator' }
            end
            lines[index] = chunks
          end
          view:decorate(row, 0, { virt_lines = lines })
        end
        for i, pos in ipairs(pipes) do
          local text = margins[i] or ''
          if i == 1 then
            text = '│' .. text
          end
          if pos >= 0 and pos < #data.line then
            view:replace(row, pos, pos + 1, text, 'WinSeparator')
          else
            view:decorate(row, math.max(pos, 0), { virt_text = { { text, 'WinSeparator' } }, virt_text_pos = 'inline' })
          end
        end
      end
    end
  end
end
