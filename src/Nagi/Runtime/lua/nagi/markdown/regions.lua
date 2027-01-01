-- Each reply is its own document. The host owns the buffer's parser and
-- highlighter, including all code outside the requested ranges.
local api, ts = vim.api, vim.treesitter
local ns = api.nvim_create_namespace('nagi.inline.ranges')
local M = {}

local kinds = { markdown = 'markdown', md = 'markdown', mermaid = 'mermaid', math = 'math', html = 'html', svg = 'svg' }

-- Both the code decoration provider and the preview layout use this
-- decision. An unterminated fence has no closing delimiter while streaming.
function M.fence(node, buf)
  local first, col = node:start()
  if col ~= 0 then return end
  local last = node:named_child(node:named_child_count() - 1)
  if not last or last:type() ~= 'fenced_code_block_delimiter' or last:start() <= first then return end
  local spec = node:field('info_string')[1]
  local info = spec and ts.get_node_text(spec, buf) or ''
  local name = info:match('^%S+')
  return first, last:start(), name and kinds[name:lower()], info
end

-- Only parse inline markup in embedded documents. In particular, an info
-- string in a chat must not select arbitrary installed injection parsers.
function M.parser(buf)
  local injections = [[
    ([(inline) (pipe_table_cell)] @injection.content
      (#set! injection.language "markdown_inline"))
  ]]
  return ts._create_parser(buf, 'markdown', {
    injections = { markdown = injections, markdown_inline = '' },
  })
end

function M.validate(buf, ranges)
  if ranges == nil then return end
  assert(type(ranges) == 'table', 'expected a range or list of ranges')
  if ranges.start_row ~= nil then ranges = { ranges } end
  assert(vim.islist(ranges), 'expected a range or list of ranges')
  local count, previous = api.nvim_buf_line_count(buf), 0
  for _, spec in ipairs(ranges) do
    assert(type(spec) == 'table', 'expected a range')
    local first, stop = spec.start_row, spec.end_row
    assert(type(first) == 'number' and first % 1 == 0 and type(stop) == 'number' and stop % 1 == 0
      and first >= previous and first < stop and stop <= count, 'expected ordered, disjoint buffer ranges')
    assert(spec.filetype == 'fences' or kinds[spec.filetype], 'unsupported preview filetype')
    previous = stop
  end
  return ranges
end

function M.clear(buf)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
end

function M.set(buf, ranges)
  M.clear(buf)
  if not ranges then return { all = true } end
  local labels = {}
  for _, spec in ipairs(ranges) do
    -- Insertions at either boundary belong to the host. A deleted reply
    -- must not accidentally start rendering the next prompt in its place.
    local id = api.nvim_buf_set_extmark(buf, ns, spec.start_row, 0, {
      end_row = spec.end_row, end_col = 0, right_gravity = true, end_right_gravity = false,
      invalidate = true, undo_restore = false,
    })
    labels[id] = kinds[spec.filetype] or 'fences'
  end
  return labels
end

local function block(view, media, kind, first, stop, padding)
  if stop - first > 128 then return end
  local lines = api.nvim_buf_get_lines(view.buf, first + padding, stop - padding, false)
  local width = kind == 'html' and math.min(1024, math.floor(view.width * view.cell_width)) or nil
  media:add(kind, table.concat(lines, '\n'), first, stop - 1, nil, nil, width, padding > 0)
end

-- Keep separate trees, with original buffer coordinates, even for adjacent
-- messages. Only the outer document may introduce another Markdown document.
function M.draw(view, state, media, document)
  local buf = view.buf
  local embedded = {}
  local function visit(parser, root, kind, outer)
    local host = not state.inline and outer
    if kind == 'markdown' then document(view, parser, root, media, host) end
    for _, node in state.fences:iter_captures(root, buf, view.first, view.stop) do
      local first, close, language = M.fence(node, buf)
      if first and close > first + 1 then
        if language == 'markdown' then
          if outer then
            embedded[#embedded + 1] = { { first + 1, 0, close, 0 } }
            for _, row in ipairs({ first, close }) do
              if row ~= view.editing then view:decorate(row, 0, { conceal_lines = '' }) end
            end
          end
        elseif language then
          block(view, media, language, first, close + 1, 1)
        elseif host then
          -- Code padding participates in cursor positioning before redraw.
          for row = math.max(first + 1, view.first), math.min(close, view.stop) - 1 do
            view:mark(row, 0, {
              virt_text = { { '  ', 'NagiCode' } }, virt_text_pos = 'inline', right_gravity = false,
            })
          end
        end
      end
    end
  end

  local parser = state.parser
  if not state.inline or state.inline.all then
    -- With no range, parse just the block tree and skip inline injections.
    local tree = parser:parse(not state.inline and { view.first, view.stop } or nil)[1]
    visit(parser, tree:root(), state.inline and 'fences' or 'markdown', true)
  else
    local regions, types = {}, {}
    local marks = api.nvim_buf_get_extmarks(buf, ns, { view.first, 0 }, { view.stop - 1, -1 },
      { details = true, overlap = true })
    for _, mark in ipairs(marks) do
      local first, stop = mark[2], mark[4].end_row
      local kind = state.inline[mark[1]]
      if kind and first < stop and stop > view.first and not mark[4].invalid then
        if kind == 'markdown' or kind == 'fences' then
          regions[#regions + 1] = { { first, 0, stop, 0 } }
          types[#types + 1] = kind
        else
          block(view, media, kind, first, stop, 0)
        end
      end
    end
    if #regions > 0 then
      -- Never set regions on the whole-buffer parser. Tree-sitter tracks
      -- explicit boundaries across edits, even a replacement at row zero.
      state.scoped = state.scoped or M.parser(buf)
      state.scoped:set_included_regions(regions)
      for i, tree in pairs(state.scoped:parse({ view.first, view.stop })) do
        visit(state.scoped, tree:root(), types[i], true)
      end
    end
  end
  if #embedded > 0 then
    state.embedded = state.embedded or M.parser(buf)
    state.embedded:set_included_regions(embedded)
    for _, tree in pairs(state.embedded:parse({ view.first, view.stop })) do
      visit(state.embedded, tree:root(), 'markdown', false)
    end
  end
end

return M
