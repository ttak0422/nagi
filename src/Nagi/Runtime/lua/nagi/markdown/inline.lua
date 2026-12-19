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

function M.apply(view, state, root, headings, table_rows, media)
  local buf, editing = view.buf, state.editing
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
  local images, hidden = {}, {}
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
  state.parser:for_each_tree(function(tree, lang)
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
        view:decorate(row, col, { end_row = last, end_col = stop, hl_group = style })
      elseif not headings[row] then
        local text = ts.get_node_text(node, buf)
        if node:type() == 'code_span' then
          if row == last and row ~= editing and table_rows[row] ~= 'editing' then
            local n = #text:match('^`+')
            view:decorate(row, col + n, { end_col = stop - n, hl_group = 'NagiInlineCode' })
            view:replace(row, col, col + n, ' ', 'NagiInlineCode')
            view:replace(row, stop - n, stop, ' ', 'NagiInlineCode')
            if table_rows[row] then
              rendered_width(row, col, stop, text, width(text) - 2 * n + 2)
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
            view:replace(row, col, stop, label, '@markup.link.label')
            if table_rows[row] then
              rendered_width(row, col, stop, text, width(label))
            end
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
              rendered_width(row, col, stop, text, math.min(item.columns, view.width))
            end
          end
        end
      end
    end
  end)
  return hidden, images
end

return M
