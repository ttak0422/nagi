local api = vim.api
local ts = vim.treesitter
local heading = require('nagi.markdown.heading')
local inline = require('nagi.markdown.inline')
local render_table = require('nagi.markdown.table')
local Media = require('nagi.markdown.media')
local syntax = require('nagi.markdown.syntax')
local M = {}
local blocks
local alerts = {
  NOTE = 'DiagnosticInfo',
  TIP = 'DiagnosticHint',
  IMPORTANT = 'Special',
  WARNING = 'DiagnosticWarn',
  CAUTION = 'DiagnosticError',
}

-- Inline virtual text would advance the column Neovim uses to expand
-- a following tab. A one-character conceal keeps the source tab stops.
local function marker(view, row, col, stop, text, group)
  view:decorate(row, col, { end_col = stop, conceal = text, hl_group = group })
end

local function fences(view, state, root, media)
  local buf = view.buf
  for _, node in state.fences:iter_captures(root, buf, view.first, view.stop) do
    local first, col = node:start()
    local last = node:named_child(node:named_child_count() - 1)
    if col == 0 and last and last:type() == 'fenced_code_block_delimiter' and last:start() > first + 1 then
      local stop = last:start()
      local lang = api.nvim_buf_get_lines(buf, first, first + 1, false)[1]:match('^[`~]+%s*(%S+)')
      local preview = lang == 'mermaid' or lang == 'math'
      if not preview then
        -- Inline padding must participate in cursor positioning before redraw.
        for row = math.max(first + 1, view.first), math.min(stop, view.stop) - 1 do
          view:mark(row, 0, {
            virt_text = { { '  ', 'NagiCode' } },
            virt_text_pos = 'inline',
            right_gravity = false,
          })
        end
      end
      if preview and stop - first < 128 then
        local lines = api.nvim_buf_get_lines(buf, first + 1, stop, false)
        media:add(lang, table.concat(lines, '\n'), first, stop)
      end
    end
  end
end

-- Collect block ranges, measure inline content, then draw the overlays
-- whose dimensions depend on that content.
function M.apply(view, state, root, ready)
  local buf, editing = view.buf, view.editing
  local reveal_first, reveal_last = editing, editing
  local media = Media.new(view, state, ready)
  local tables, headings, table_rows = {}, {}, {}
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
            view:replace(r, 0, #line, r == row and label or '────', 'Comment')
          else
            view:decorate(r, 0, { end_row = r + 1, hl_eol = true, hl_group = 'NagiMetadata', priority = 75 })
            local key = line:match('^%s*([%w_.%-]+)%s*[:=]')
            if key then
              view:decorate(r, line:find('%S') - 1, { end_col = line:find('%S') - 1 + #key, hl_group = '@property' })
            end
          end
        end
      end
    elseif kind == 'link_reference_definition' then
      inline.definition(view, row, editing)
    elseif kind == 'pipe_table' then
      local active = editing and editing >= row and editing <= last
      if active then
        -- Table borders and cell padding disappear as a unit. Reveal the
        -- inline delimiters over the same range, including non-cursor rows.
        reveal_first, reveal_last = math.max(row, view.first), math.min(last, view.stop - 1)
      else
        tables[#tables + 1] = node
      end
      for r = math.max(row, view.first), math.min(last, view.stop - 1) do
        table_rows[r] = active and 'editing' or 'preview'
      end
    elseif (kind == 'atx_heading' or kind == 'setext_heading') and col == 0 then
      heading.collect(view, headings, node, row, last, editing)
    elseif kind == 'block_quote' then
      local start = math.max(row, view.first)
      local lines = api.nvim_buf_get_lines(buf, start, math.min(last + 1, view.stop), false)
      local label = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]:sub(col + 1):match('^>%s*%[!(%u+)%]')
      local group = alerts[label]
      for i, line in ipairs(lines) do
        local r = start + i - 1
        if r ~= editing and line:sub(col + 1, col + 1) == '>' then
          local depth = select(2, line:sub(1, col):gsub('>', ''))
          marker(
            view,
            r,
            col,
            col + 1,
            depth == 0 and '▎' or '│',
            group or (depth % 2 == 0 and 'WinSeparator' or 'Comment')
          )
          if group and r == row then
            local a, b = line:find('[!' .. label .. ']', col + 1, true)
            view:replace(r, a - 1, b, label, group)
          end
        end
      end
    elseif row ~= editing then
      if kind == 'thematic_break' then
        local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        view:replace(row, col, #line, ('─'):rep(math.min(80, math.max(3, view.width - col - 1))), 'WinSeparator')
      elseif kind:find('^list_marker') then
        -- Nested marker nodes can include indentation as well as trailing spaces.
        local first, final = ts.get_node_text(node, buf):find('%S+')
        if first then
          local pos = col + first - 1
          if kind == 'list_marker_dot' or kind == 'list_marker_parenthesis' then
            view:decorate(row, pos, { end_col = col + final, hl_group = '@markup.list' })
          else
            marker(view, row, pos, col + final, '•', '@markup.list')
          end
        end
      elseif kind:find('^task_list') then
        local done = kind == 'task_list_marker_checked'
        marker(
          view,
          row,
          col,
          stop,
          done and '☑' or '☐',
          done and '@markup.list.checked' or '@markup.list.unchecked'
        )
      end
    end
  end
  local hidden, images, styles = inline.apply(view, state, root, headings, table_rows, media)
  for row, h in pairs(headings) do
    heading.draw(view, row, h)
  end
  for _, node in ipairs(tables) do
    render_table(view, node, hidden, images, styles)
  end
  for row, spans in pairs(hidden) do
    for pos, span in pairs(spans) do
      if span.text and not span.moved then
        view:replace(row, pos, span.stop, span.text, span.group)
      elseif not syntax.can_reveal and row ~= editing and not table_rows[row] and span.conceal then
        view:decorate(row, pos, { end_col = span.stop, conceal = span.conceal })
      end
    end
  end
  fences(view, state, root, media)
  if syntax.can_reveal and reveal_first and reveal_first >= view.first and reveal_last < view.stop then
    view:decorate(reveal_first, 0, { end_row = reveal_last + 1, end_col = 0, conceal = false })
  end
  view:finish()
  media:finish()
end

return M
