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

local function mark(buf, ns, row, col, opts)
  opts.priority = 210
  api.nvim_buf_set_extmark(buf, ns, row, col, opts)
end

local function replace(buf, ns, row, col, stop, text, group)
  mark(buf, ns, row, col, {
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
  if not query then return end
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

local function table_layout(buf, ns, node, hidden)
  local rows, sizes, alignment = {}, {}, {}
  for child in node:iter_children() do
    local row, col = child:start()
    if col ~= 0 then return end
    local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
    local cells, pipes = {}, {}
    for token in child:iter_children() do
      if token:type() == '|' then pipes[#pipes + 1] = select(2, token:start()) end
    end
    if not pipes[1] then return end
    if line:sub(1, pipes[1]):find('%S') then table.insert(pipes, 1, -1) end
    if line:sub(pipes[#pipes] + 2):find('%S') then pipes[#pipes + 1] = #line end
    for i = 1, #pipes - 1 do
      local first, stop = pipes[i] + 1, pipes[i + 1]
      local content = line:sub(first + 1, stop)
      local w = width(content)
      for pos, n in pairs(hidden[row] or {}) do
        if first <= pos and pos < stop then w = w - n end
      end
      if child:type() == 'pipe_table_delimiter_row' then
        local spec = vim.trim(content)
        alignment[i] = spec:sub(-1) == ':' and (spec:sub(1, 1) == ':' and 'center' or 'right') or 'left'
      else
        local leading = #content:match('^%s*')
        local trailing = #content:match('%s*$')
        if leading == #content then trailing = 0 end
        local ink = math.max(0, w - leading - trailing)
        sizes[i] = math.max(sizes[i] or 3, ink + 2, ink + 2 * math.max(leading, trailing))
        cells[i] = { first, stop, ink, leading, trailing }
      end
    end
    rows[#rows + 1] = { row = row, cells = cells, pipes = pipes, line = line }
  end
  if #sizes == 0 then return end
  for _, data in ipairs(rows) do
    local row, pipes = data.row, data.pipes
    if #data.cells == 0 then
      local n = #sizes + 1
      for _, w in ipairs(sizes) do
        n = n + w
      end
      replace(buf, ns, row, 0, #data.line, ('─'):rep(n), 'WinSeparator')
    else
      -- Attach both margins to their shared separator so extmark ordering at
      -- an empty cell or at the same byte cannot move a margin across the pipe.
      local margins = {}
      for i, cell in ipairs(data.cells) do
        local _, _, ink, l, r = unpack(cell)
        local space = sizes[i] - ink
        local left = alignment[i] == 'center' and math.floor(space / 2) or alignment[i] == 'right' and space - 1 or 1
        left = math.max(l, math.min(space - r, left))
        margins[i] = (margins[i] or '') .. (' '):rep(left - l)
        margins[i + 1] = (' '):rep(space - left - r) .. '│'
      end
      for i, pos in ipairs(pipes) do
        local text = margins[i] or ''
        if i == 1 then text = '│' .. text end
        if pos >= 0 and pos < #data.line then
          replace(buf, ns, row, pos, pos + 1, text, 'WinSeparator')
        else
          mark(buf, ns, row, math.max(pos, 0), { virt_text = { { text, 'WinSeparator' } }, virt_text_pos = 'inline' })
        end
      end
    end
  end
end

-- Heading overlays are virtual text: they do not inherit inline extmarks.
-- Split only at syntax boundaries, keeping byte offsets for multibyte titles.
local function heading(buf, ns, row, h)
  local top, bottom = {}, {}
  local w = 0
  local function append(text, groups)
    if text == '' then return end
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
        if c > pos then next_pos = math.min(next_pos, c) end
      end
      append(h.text:sub(pos - h.indent + 1, next_pos - h.indent), groups)
      pos = next_pos
    end
  end
  local extra = math.max(w - h.indent, h.cover - w)
  local padding = (' '):rep(extra)
  append(padding, {})
  -- Overlays do not advance EOL. Reserve the enlarged title's trailing cells
  -- before other annotations without affecting cursor positions or wrapping.
  api.nvim_buf_set_extmark(buf, ns, row, 0, {
    virt_text = { { padding } }, virt_text_pos = 'eol', priority = 0,
  })
  local opts = { virt_text_pos = 'overlay', virt_text = top }
  if h.underline then
    mark(buf, ns, row + 1, 0, { virt_text_pos = 'overlay', virt_text = bottom })
  else
    opts.virt_lines = { bottom }
  end
  mark(buf, ns, row, 0, opts)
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
    if kind == 'link_destination' then return ts.get_node_text(child, buf) end
    if kind == 'link_label' or kind == 'image_description' then label = ts.get_node_text(child, buf) end
  end
  return label and references[reference_key(label)]
end

function M.apply(buf, ns, parser, root, editing, indents, media)
  blocks = blocks
    or ts.query.parse(
      'markdown',
      [[
    [(block_quote) (pipe_table) (thematic_break) (link_reference_definition) (atx_heading) (setext_heading)
     (list_marker_minus) (list_marker_plus) (list_marker_star)
     (task_list_marker_checked) (task_list_marker_unchecked)] @block
  ]]
    )
  inline = inline
    or ts.query.parse(
      'markdown_inline',
      [[
    [(shortcut_link) (image) (latex_block) (strong_emphasis) (emphasis) (strikethrough)] @inline
  ]]
    )
  local references = {}
  local tables, hidden, headings, table_rows = {}, {}, {}, {}
  local function rendered_width(row, col, stop, text, columns)
    -- A preview replaces the whole span, including any concealed punctuation.
    local offsets = hidden[row] or {}
    for pos in pairs(offsets) do
      if col <= pos and pos < stop then offsets[pos] = nil end
    end
    offsets[col] = width(text) - columns
    hidden[row] = offsets
  end
  for _, node in blocks:iter_captures(root, buf) do
    local kind = node:type()
    local row, col, last, stop = node:range()
    if stop == 0 then last = last - 1 end
    if kind == 'link_reference_definition' then
      local label = node:named_child(0)
      local target = node:named_child(1)
      if label and target and target:type() == 'link_destination' then
        local key = reference_key(ts.get_node_text(label, buf))
        references[key] = references[key] or ts.get_node_text(target, buf)
      end
    elseif kind == 'pipe_table' then
      local active = editing and editing >= row and editing <= last
      if not active then tables[#tables + 1] = node end
      for r = row, last do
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
      local lines = api.nvim_buf_get_lines(buf, row, last + 1, false)
      local label = lines[1]:sub(col + 1):match('^>%s*%[!(%u+)%]')
      local group = alerts[label]
      for i, line in ipairs(lines) do
        local r = row + i - 1
        if r ~= editing and line:sub(col + 1, col + 1) == '>' then
          replace(buf, ns, r, col, col + 1, '▎', group or 'WinSeparator')
          if group and i == 1 then
            local a, b = line:find('[!' .. label .. ']', col + 1, true)
            replace(buf, ns, r, a - 1, b, label, group)
          end
        end
      end
    elseif row ~= editing then
      if kind == 'thematic_break' then
        local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        replace(
          buf,
          ns,
          row,
          col,
          #line,
          ('─'):rep(math.min(80, math.max(3, vim.api.nvim_win_get_width(0) - col - 1))),
          'WinSeparator'
        )
      elseif kind:find('^task_list') then
        local done = kind == 'task_list_marker_checked'
        replace(
          buf,
          ns,
          row,
          col,
          stop,
          done and '☑' or '☐',
          done and '@markup.list.checked' or '@markup.list.unchecked'
        )
      else
        replace(buf, ns, row, col, col + 1, '•', '@markup.list')
      end
    end
  end
  parser:for_each_tree(function(tree, lang)
    if lang:lang() ~= 'markdown_inline' then return end
    local first = tree:root():start()
    if table_rows[first] == 'preview' or headings[first] then hidden_widths(buf, tree, hidden, headings) end
    for _, node in inline:iter_captures(tree:root(), buf) do
      local row, col, last, stop = node:range()
      local style = typography[node:type()]
      if style and headings[row] then
        for r = row, last do
          local h = headings[r]
          if h then h.spans[#h.spans + 1] = { r == row and col or 0, r == last and stop or #h.text, style } end
        end
      elseif style then
        mark(buf, ns, row, col, { end_row = last, end_col = stop, hl_group = style })
      elseif not headings[row] then
        local text = ts.get_node_text(node, buf)
        if node:type() == 'shortcut_link' then
          local id = text:match('^%[%^([^%]]+)%]$')
          if id and row ~= editing and table_rows[row] ~= 'editing' then
            local digits = { '⁰', '¹', '²', '³', '⁴', '⁵', '⁶', '⁷', '⁸', '⁹' }
            local label = id:match('^%d+$') and id:gsub('%d', function(d) return digits[tonumber(d) + 1] end)
              or '⁽' .. id .. '⁾'
            replace(buf, ns, row, col, stop, label, '@markup.link.label')
            if table_rows[row] then rendered_width(row, col, stop, text, width(label)) end
          end
        else
          local path = node:type() == 'image' and destination(node, buf, references)
          local item = media(node, text, row, col, last, stop, path)
          if item then
            item.table_row = table_rows[row]
            if item.width and item.table_row == 'preview' then rendered_width(row, col, stop, text, item.columns) end
          end
        end
      end
    end
  end)
  for row, h in pairs(headings) do
    if editing == row then h.hidden = {} end
    heading(buf, ns, row, h)
  end
  for _, node in ipairs(tables) do
    table_layout(buf, ns, node, hidden)
  end
end
return M
