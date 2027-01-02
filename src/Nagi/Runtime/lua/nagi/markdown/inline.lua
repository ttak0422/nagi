local api = vim.api
local ts = vim.treesitter
local width = vim.fn.strdisplaywidth
local M = {}
local inline
local typography = {
  strong_emphasis = 'NagiStrong',
  emphasis = 'NagiEmphasis',
  strikethrough = 'NagiStrike',
}

-- Account for concealed delimiters using the active inline query, including
-- offsets for escaped pipes. Byte ranges are distinct from display columns.
local function hidden_widths(buf, tree, hidden, headings, styles)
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
        hidden[r][c] = { stop = stop, columns = width(conceal), conceal = conceal }
      end
    elseif query.captures[id]:match('^markup%.link') then
      local row, col, last, stop = node:range()
      if row == last and not headings[row] then
        styles[row] = styles[row] or {}
        table.insert(styles[row], { col, stop, '@' .. query.captures[id] })
      end
    end
  end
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

function M.definition(view, row, editing)
  local line = api.nvim_buf_get_lines(view.buf, row, row + 1, false)[1]
  local id = line:match('^%[%^([^%]]+)%]:')
  if not id or row == editing then
    return false
  end
  view:replace(row, 0, #id + 4, '〔' .. id .. '〕', '@markup.link.label')
  return true
end

function M.apply(view, parser, root, headings, table_rows, media, manual_conceal)
  local buf, editing = view.buf, view.editing
  inline = inline
    or ts.query.parse(
      'markdown_inline',
      [[
    [(shortcut_link) (code_span) (image) (latex_block) (strong_emphasis) (emphasis)
     (strikethrough) (emphasis_delimiter) (html_tag)] @inline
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
  local images, hidden, styles = {}, {}, {}
  local function rendered_width(row, col, stop, span)
    -- A preview replaces the whole span, including any concealed punctuation.
    local offsets = hidden[row] or {}
    for pos in pairs(offsets) do
      if col <= pos and pos < stop then
        offsets[pos] = nil
      end
    end
    span.stop = stop
    offsets[col] = span
    hidden[row] = offsets
  end
  -- A replacement after a table line break belongs on the continuation.
  local function replace(row, col, stop, text, group)
    if table_rows[row] == 'preview' then
      rendered_width(row, col, stop, { columns = width(text), text = text, group = group })
    else
      view:replace(row, col, stop, text, group)
    end
  end
  local children = parser:children().markdown_inline
  if not children then return hidden, images, styles end
  -- A parser can contain multiple independent replies. Don't descend into
  -- injections in code samples, or visit another reply's inline markup.
  local start, _, finish, col = root:range()
  local stop_row = math.min(view.stop, finish + (col > 0 and 1 or 0))
  children:for_each_tree(function(tree, lang)
    if lang ~= children then return end
    local first, _, last = tree:root():range()
    if first < start or first >= stop_row or last < view.first then
      return
    end
    if manual_conceal or table_rows[first] == 'preview' or headings[first] then
      hidden_widths(buf, tree, hidden, headings, styles)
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
        view:decorate(row, col, { end_row = last, end_col = stop, hl_group = style })
        if table_rows[row] == 'preview' then
          styles[row] = styles[row] or {}
          table.insert(styles[row], { col, stop, style })
        end
      elseif node:type() == 'emphasis_delimiter' then
        -- A host can replace the highlighter without the default conceal rules.
        -- Headings and tables already account for these in their layout.
        if not manual_conceal and row ~= editing and not headings[row] and not table_rows[row] then
          view:decorate(row, col, { end_col = stop, conceal = '' })
        end
      elseif node:type() == 'html_tag' then
        if table_rows[row] == 'preview' and ts.get_node_text(node, buf):lower():match('^<br%s*/?>$') then
          rendered_width(row, col, stop, { columns = 0, newline = true })
        end
      elseif not headings[row] then
        local text = ts.get_node_text(node, buf)
        if node:type() == 'code_span' then
          if row == last and row ~= editing and table_rows[row] ~= 'editing' then
            local n = #text:match('^`+')
            view:decorate(row, col + n, { end_col = stop - n, hl_group = 'NagiInlineCode' })
            replace(row, col, col + n, ' ', 'NagiInlineCode')
            replace(row, stop - n, stop, ' ', 'NagiInlineCode')
            if table_rows[row] then
              styles[row] = styles[row] or {}
              table.insert(styles[row], { col, stop, 'NagiInlineCode' })
            end
          end
        elseif node:type() == 'shortcut_link' then
          local id = text:match('^%[%^([^%]]+)%]$')
          if id and col == 0 and M.definition(view, row, editing) then
            -- The definition includes its colon.
          elseif id and row ~= editing and table_rows[row] ~= 'editing' then
            local digits = { '⁰', '¹', '²', '³', '⁴', '⁵', '⁶', '⁷', '⁸', '⁹' }
            local label = id:match('^%d+$') and id:gsub('%d', function(d)
              return digits[tonumber(d) + 1]
            end) or '⁽' .. id .. '⁾'
            replace(row, col, stop, label, '@markup.link.label')
          end
        else
          local path = node:type() == 'image' and destination(node, buf, references)
          local item = media:inline(node, text, row, col, last, stop, path)
          if item then
            item.table_row = table_rows[row]
            if item.width and item.table_row == 'preview' then
              if item.kind == 'image' then
                images[row] = images[row] or {}
                images[row][col] = item
              end
              rendered_width(row, col, item.stop or stop, { columns = math.min(item.columns, view.width), media = item })
            end
          end
        end
      end
    end
  end)
  return hidden, images, styles
end

return M
