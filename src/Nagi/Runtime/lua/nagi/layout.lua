-- Decorations live on the original source ranges. In particular, do not replace
-- table cells with strings: the editor owns their inline highlighting and cursor.
local api = vim.api
local ts = vim.treesitter
local width = vim.fn.strdisplaywidth
local M = {}
local blocks, inline
local typography = {
  strong_emphasis = 'NagiStrong',
  emphasis = 'NagiEmphasis',
  strikethrough = 'NagiStrike',
}
local alerts = {
  NOTE = 'DiagnosticInfo',
  TIP = 'DiagnosticHint',
  IMPORTANT = 'Special',
  WARNING = 'DiagnosticWarn',
  CAUTION = 'DiagnosticError',
}

local function mark(view, row, col, opts)
  opts.priority = opts.priority or 210
  view:mark(row, col, opts)
end

local function replace(view, row, col, stop, text, group)
  mark(view, row, col, {
    end_col = stop,
    conceal = '',
    virt_text = { { text, group } },
    virt_text_pos = 'inline',
  })
end

-- Account for concealed delimiters using the active inline query, including
-- offsets for escaped pipes. Byte ranges are distinct from display columns.
local function hidden_widths(buf, tree, hidden, headings)
  local query = ts.query.get('markdown_inline', 'highlights')
  if not query then
    return
  end
  for id, node, meta in query:iter_captures(tree:root(), buf) do
    local attrs = meta[id] or {}
    local conceal = attrs.conceal or meta.conceal
    if conceal then
      local r, c, _, e, stop = unpack(ts.get_range(node, buf, attrs))
      if r == e and headings[r] then
        headings[r].hidden[c] = { stop, conceal }
      elseif r == e then
        hidden[r] = hidden[r] or {}
        hidden[r][c] = width(ts.get_node_text(node, buf, { metadata = attrs })) - width(conceal)
      end
    end
  end
end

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

local function table_layout(buf, view, node, hidden, images)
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
      for pos, n in pairs(hidden[row] or {}) do
        if first <= pos and pos < stop then
          w = w - n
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
      mark(view, header.row, cell[1], { end_col = cell[2], hl_group = 'NagiTableHeader', priority = 80 })
    end
  end
  for _, data in ipairs(rows) do
    if data.row >= view.first and data.row < view.stop then
      local row, pipes = data.row, data.pipes
      if #data.cells == 0 then
        replace(view, row, 0, #data.line, ('─'):rep(total), 'WinSeparator')
      else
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
          mark(view, row, 0, { virt_lines = lines })
        end
        for i, pos in ipairs(pipes) do
          local text = margins[i] or ''
          if i == 1 then
            text = '│' .. text
          end
          if pos >= 0 and pos < #data.line then
            replace(view, row, pos, pos + 1, text, 'WinSeparator')
          else
            mark(view, row, math.max(pos, 0), { virt_text = { { text, 'WinSeparator' } }, virt_text_pos = 'inline' })
          end
        end
      end
    end
  end
end

-- Heading overlays are virtual text: they do not inherit inline extmarks.
-- Split only at syntax boundaries, keeping byte offsets for multibyte titles.
local function heading(view, row, h)
  local top, bottom = {}, {}
  local w = 0
  local function append(text, groups)
    if text == '' then
      return
    end
    w = w + width(text)
    top[#top + 1] = { text, { 'NagiHeadingTop' .. h.level, unpack(groups) } }
    bottom[#bottom + 1] = { text, { 'NagiHeadingBottom' .. h.level, unpack(groups) } }
  end
  append((' '):rep(h.indent), {})
  local pos, stop = h.indent, h.indent + #h.text
  while pos < stop do
    local skip = h.hidden[pos]
    if skip and skip[1] > pos then
      append(skip[2], {})
      pos = skip[1]
    else
      local groups, next_pos = {}, stop
      for _, span in ipairs(h.spans) do
        if span[1] > pos then
          next_pos = math.min(next_pos, span[1])
        elseif span[2] > pos then
          groups[#groups + 1] = span[3]
          next_pos = math.min(next_pos, span[2])
        end
      end
      for c in pairs(h.hidden) do
        if c > pos then
          next_pos = math.min(next_pos, c)
        end
      end
      append(h.text:sub(pos - h.indent + 1, next_pos - h.indent), groups)
      pos = next_pos
    end
  end
  -- Let Neovim wrap long titles, retaining the source's cursor and inline faces.
  if w > view.width or h.cover > view.width then
    for _, span in ipairs(h.spans) do
      mark(view, row, span[1], { end_col = span[2], hl_group = span[3] })
    end
    return
  end
  local extra = math.min(view.width - w, math.max(w - h.indent, h.cover - w))
  local padding = (' '):rep(extra)
  append(padding, {})
  -- Overlays do not advance EOL. Reserve the enlarged title's trailing cells
  -- before other annotations without affecting cursor positions or wrapping.
  mark(view, row, 0, {
    virt_text = { { padding } },
    virt_text_pos = 'eol',
    priority = 0,
  })
  local opts = { virt_text_pos = 'overlay', virt_text = top }
  if h.underline then
    mark(view, row + 1, 0, { virt_text_pos = 'overlay', virt_text = bottom })
  else
    opts.virt_lines = { bottom }
  end
  mark(view, row, 0, opts)
end

local function reference_key(text)
  local label = text:match('^%[(.*)%]$') or text
  local normalized = vim.trim(label):gsub('%s+', ' ')
  return vim.fn.tolower(normalized)
end

-- Definitions may follow the image. Full, collapsed and shortcut forms use
-- the same destination policy as an explicit inline image.
local function destination(node, buf, references)
  local label
  for child in node:iter_children() do
    local kind = child:type()
    if kind == 'link_destination' then
      return ts.get_node_text(child, buf)
    end
    if kind == 'link_label' or kind == 'image_description' then
      label = ts.get_node_text(child, buf)
    end
  end
  return label and references[reference_key(label)]
end

function M.apply(buf, view, parser, root, editing, indents, media)
  blocks = blocks
    or ts.query.parse(
      'markdown',
      [[
    [(block_quote) (pipe_table) (thematic_break) (atx_heading) (setext_heading)
     (minus_metadata) (plus_metadata) (link_reference_definition)
     (list_marker_dot) (list_marker_parenthesis) (list_marker_minus) (list_marker_plus) (list_marker_star)
     (task_list_marker_checked) (task_list_marker_unchecked)] @block
  ]]
    )
  inline = inline
    or ts.query.parse(
      'markdown_inline',
      [[
    [(shortcut_link) (code_span) (image) (latex_block) (strong_emphasis) (emphasis) (strikethrough)] @inline
  ]]
    )
  local references = setmetatable({}, {
    __index = function(refs, key)
      -- Reference definitions may be outside the viewport.
      setmetatable(refs, nil)
      local query = ts.query.parse('markdown', '(link_reference_definition) @ref')
      for _, def in query:iter_captures(root, buf) do
        local label, target = def:named_child(0), def:named_child(1)
        if label and target and target:type() == 'link_destination' then
          local name = reference_key(ts.get_node_text(label, buf))
          refs[name] = refs[name] or ts.get_node_text(target, buf)
        end
      end
      return refs[key]
    end,
  })
  local images = {}
  local tables, hidden, headings, table_rows = {}, {}, {}, {}
  local function definition(row, line)
    local id = line:match('^%[%^([^%]]+)%]:')
    if not id or row == editing then
      return false
    end
    replace(view, row, 0, #id + 4, '〔' .. id .. '〕', '@markup.link.label')
    return true
  end
  local function rendered_width(row, col, stop, text, columns)
    -- A preview replaces the whole span, including any concealed punctuation.
    local offsets = hidden[row] or {}
    for pos in pairs(offsets) do
      if col <= pos and pos < stop then
        offsets[pos] = nil
      end
    end
    offsets[col] = width(text) - columns
    hidden[row] = offsets
  end
  for _, node in blocks:iter_captures(root, buf, view.first, view.stop) do
    local kind = node:type()
    local row, col, last, stop = node:range()
    if stop == 0 then
      last = last - 1
    end
    if kind == 'minus_metadata' or kind == 'plus_metadata' then
      if not editing or editing < row or editing > last then
        local label = kind == 'minus_metadata' and 'YAML' or 'TOML'
        for r = math.max(row, view.first), math.min(last, view.stop - 1) do
          local line = api.nvim_buf_get_lines(buf, r, r + 1, false)[1]
          if r == row or r == last then
            replace(view, r, 0, #line, r == row and label or '────', 'Comment')
          else
            mark(view, r, 0, { end_row = r + 1, hl_eol = true, hl_group = 'NagiMetadata', priority = 75 })
            local key = line:match('^%s*([%w_.%-]+)%s*[:=]')
            if key then
              mark(view, r, line:find('%S') - 1, { end_col = line:find('%S') - 1 + #key, hl_group = '@property' })
            end
          end
        end
      end
    elseif kind == 'link_reference_definition' then
      definition(row, api.nvim_buf_get_lines(buf, row, row + 1, false)[1])
    elseif kind == 'pipe_table' then
      local active = editing and editing >= row and editing <= last
      if not active then
        tables[#tables + 1] = node
      end
      for r = math.max(row, view.first), math.min(last, view.stop - 1) do
        table_rows[r] = active and 'editing' or 'preview'
      end
    elseif kind == 'atx_heading' and col == 0 then
      local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      local prefix, spaces, text = line:match('^(#+)( +)(.+)$')
      if prefix and #prefix <= 6 and not line:find('\t') then
        text = vim.trim((text:gsub('%s+#+%s*$', '')))
        if width(text) > 0 then
          local indent = #prefix + #spaces
          indents[row + 1] = indent
          headings[row] =
            { level = #prefix, text = text, indent = indent, cover = width(line), hidden = {}, spans = {} }
        end
      end
    elseif kind == 'setext_heading' and col == 0 then
      local level = node:named_child(1):type() == 'setext_h1_underline' and 1 or 2
      local lines = api.nvim_buf_get_lines(buf, row, last + 1, false)
      if not editing or editing < row or editing > last then
        for i = 1, #lines - 1 do
          headings[row + i - 1] = {
            level = level,
            text = lines[i],
            indent = 0,
            cover = math.max(width(lines[i]), #lines[#lines]),
            underline = i == #lines - 1,
            hidden = {},
            spans = {},
          }
        end
      end
    elseif kind == 'block_quote' then
      local start = math.max(row, view.first)
      local lines = api.nvim_buf_get_lines(buf, start, math.min(last + 1, view.stop), false)
      local label = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]:sub(col + 1):match('^>%s*%[!(%u+)%]')
      local group = alerts[label]
      for i, line in ipairs(lines) do
        local r = start + i - 1
        if r ~= editing and line:sub(col + 1, col + 1) == '>' then
          local depth = select(2, line:sub(1, col):gsub('>', ''))
          replace(
            view,
            r,
            col,
            col + 1,
            depth == 0 and '▎' or '│',
            group or (depth % 2 == 0 and 'WinSeparator' or 'Comment')
          )
          if group and r == row then
            local a, b = line:find('[!' .. label .. ']', col + 1, true)
            replace(view, r, a - 1, b, label, group)
          end
        end
      end
    elseif row ~= editing then
      if kind == 'thematic_break' then
        local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        replace(view, row, col, #line, ('─'):rep(math.min(80, math.max(3, view.width - col - 1))), 'WinSeparator')
      elseif kind == 'list_marker_dot' or kind == 'list_marker_parenthesis' then
        local marker = vim.trim(ts.get_node_text(node, buf))
        mark(view, row, col, { end_col = col + #marker, hl_group = '@markup.list' })
      elseif kind:find('^task_list') then
        local done = kind == 'task_list_marker_checked'
        replace(
          view,
          row,
          col,
          stop,
          done and '☑' or '☐',
          done and '@markup.list.checked' or '@markup.list.unchecked'
        )
      else
        replace(view, row, col, col + 1, '•', '@markup.list')
      end
    end
  end
  parser:for_each_tree(function(tree, lang)
    if lang:lang() ~= 'markdown_inline' then
      return
    end
    local first, _, last = tree:root():range()
    if first >= view.stop or last < view.first then
      return
    end
    if table_rows[first] == 'preview' or headings[first] then
      hidden_widths(buf, tree, hidden, headings)
    end
    for _, node in inline:iter_captures(tree:root(), buf, view.first, view.stop) do
      local row, col, last, stop = node:range()
      local style = typography[node:type()]
      if style and headings[row] then
        for r = row, last do
          local h = headings[r]
          if h then
            h.spans[#h.spans + 1] = { r == row and col or 0, r == last and stop or #h.text, style }
          end
        end
      elseif style then
        mark(view, row, col, { end_row = last, end_col = stop, hl_group = style })
      elseif not headings[row] then
        local text = ts.get_node_text(node, buf)
        if node:type() == 'code_span' then
          if row == last and row ~= editing and table_rows[row] ~= 'editing' then
            local n = #text:match('^`+')
            mark(view, row, col + n, { end_col = stop - n, hl_group = 'NagiInlineCode' })
            replace(view, row, col, col + n, ' ', 'NagiInlineCode')
            replace(view, row, stop - n, stop, ' ', 'NagiInlineCode')
            if table_rows[row] then
              rendered_width(row, col, stop, text, width(text) - 2 * n + 2)
            end
          end
        elseif node:type() == 'shortcut_link' then
          local id = text:match('^%[%^([^%]]+)%]$')
          if id and col == 0 and definition(row, api.nvim_buf_get_lines(buf, row, row + 1, false)[1]) then
            -- The definition includes its colon.
          elseif id and row ~= editing and table_rows[row] ~= 'editing' then
            local digits = { '⁰', '¹', '²', '³', '⁴', '⁵', '⁶', '⁷', '⁸', '⁹' }
            local label = id:match('^%d+$') and id:gsub('%d', function(d)
              return digits[tonumber(d) + 1]
            end) or '⁽' .. id .. '⁾'
            replace(view, row, col, stop, label, '@markup.link.label')
            if table_rows[row] then
              rendered_width(row, col, stop, text, width(label))
            end
          end
        else
          local path = node:type() == 'image' and destination(node, buf, references)
          local item = media(node, text, row, col, last, stop, path)
          if item then
            item.table_row = table_rows[row]
            if item.width and item.table_row == 'preview' then
              if item.kind == 'image' then
                images[row] = images[row] or {}
                images[row][col] = item
              end
              rendered_width(row, col, stop, text, math.min(item.columns, view.width))
            end
          end
        end
      end
    end
  end)
  for row, h in pairs(headings) do
    if editing == row then
      h.hidden = {}
    end
    heading(view, row, h)
  end
  for _, node in ipairs(tables) do
    table_layout(buf, view, node, hidden, images)
  end
end
return M
