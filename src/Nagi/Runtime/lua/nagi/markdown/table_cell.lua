-- Keep byte offsets for the editable first line. Only continuations need
-- virtual text, so leave the common single-line case on the source buffer.
local width = vim.fn.strdisplaywidth
local M = {}

-- Every row contributes to column widths. Only rows in the layout range
-- need byte positions, wrapping and cursor targets after measurement.
function M.measure(line, first, stop, spans, positions, keep)
  local value = line:sub(first + 1, stop)
  local l, r = #value:match('^%s*'), #value:match('%s*$')
  if l == #value then r = 0 end
  first, stop = first + l, stop - r
  local start, columns, longest, minimum, multiline = first, 0, 0, 2, false
  for _, pos in ipairs(positions) do
    if pos >= stop then break end
    if pos >= start then
      local span = spans[pos]
      columns = columns + width(line:sub(start + 1, pos))
      if span.newline then
        multiline = true
        longest, columns = math.max(longest, columns), 0
      else
        columns = columns + span.columns
        minimum = math.max(minimum, span.columns)
      end
      start = span.stop
    end
  end
  local ink = math.max(longest, columns + width(line:sub(start + 1, stop)))
  local cell = keep and { first = first, stop = stop, l = l, r = r, ink = ink, multiline = multiline }
  return ink + 2 * math.max(1, l, r), math.min(ink, minimum) + 2, cell
end

local function glyphs(data, cell)
  local result, col, skip = {}, cell.first, cell.first
  -- Vim's character boundaries keep combining marks and emoji sequences intact.
  for _, char in ipairs(vim.fn.split(data.line:sub(cell.first + 1, cell.stop), [[\zs]])) do
    if col >= skip then
      local span = data.spans[col]
      if span then
        skip = span.stop
        if span.newline then
          result[#result + 1] = { col = col, newline = true }
        elseif span.columns > 0 then
          local text = span.text or span.conceal
          if span.media then
            local key = tostring(span.media.id)
            text = key .. (' '):rep(span.columns - #key)
          end
          result[#result + 1] = { col = col, text = text, columns = span.columns, span = span }
        end
      else
        result[#result + 1] = { col = col, text = char, columns = width(char), space = char == ' ' }
      end
    end
    col = col + #char
  end
  return result
end

-- Japanese text has break opportunities between wide characters. Keep an
-- opening bracket with the next character and punctuation with its preceding one.
local function boundary(left, right)
  if right.space then return true end
  if left.space then return false end
  if left.columns ~= 2 and right.columns ~= 2 then return false end
  return not ('（「『【〈《［'):find(left.text, 1, true)
    and not ('、。，．！？：；）」』】〉》］ー'):find(right.text, 1, true)
end

local function append(data, chunks, glyph)
  local span = glyph.span
  if span and span.media then
    chunks[#chunks + 1] = { glyph.text, 'NagiPreview' }
    return
  end
  -- Inherit CursorLine when the continuation is drawn over the source.
  local groups = { data.header and 'NagiTableHeader' or 0 }
  for _, style in ipairs(data.styles) do
    if style[1] <= glyph.col and glyph.col < style[2] then groups[#groups + 1] = style[3] end
  end
  if span and span.group then groups[#groups + 1] = span.group end
  local last = chunks[#chunks]
  if last and vim.deep_equal(last[2], groups) then
    last[1] = last[1] .. glyph.text
  else
    chunks[#chunks + 1] = { glyph.text, groups }
  end
end

-- Keep the source byte for each selectable glyph. A rendered cell can
-- contain wide text, concealed markup and explicit breaks in any order.
local function segment(data, chars, from, stop, ink, fallback)
  local line = { ink = ink, chunks = {}, bytes = {} }
  local x = 0
  for i = from, stop - 1 do
    local glyph = chars[i]
    append(data, line.chunks, glyph)
    line.bytes[x] = glyph.col
    x = x + glyph.columns
  end
  if stop == from then line.bytes[0] = chars[from] and chars[from].col or fallback end
  return line
end

function M.first(data, cell)
  if cell.lines then return cell.lines[0] end
  local chars = glyphs(data, cell)
  return segment(data, chars, 1, #chars + 1, cell.ink, cell.first)
end

function M.wrap(view, data, cell, limit)
  if not cell.multiline and cell.ink <= limit then return 1 end
  local chars, from = glyphs(data, cell), 1
  local lines = {}
  cell.lines = lines
  repeat
    local i, used, gap, before = from, 0
    while chars[i] and not chars[i].newline do
      if i > from and boundary(chars[i - 1], chars[i]) then
        gap, before = i, used
      end
      if used + chars[i].columns > limit and i > from then break end
      used = used + chars[i].columns
      i = i + 1
    end
    if gap and chars[i] and not chars[i].newline then
      i, used = gap, before
    end
    local line = segment(data, chars, from, i, used, cell.stop - 1)
    if from == 1 then
      lines[0] = line
      cell.ink = used
      if chars[i] then
        local cut = chars[i].col
        view:decorate(data.row, cut, { end_col = cell.stop, conceal = '' })
        for _, pos in ipairs(data.positions) do
          if pos >= cut and pos < cell.stop then
            local span = data.spans[pos]
            span.moved = true
            if span.media then span.media.table_continuation = true end
          end
        end
      end
    else
      lines[#lines + 1] = line
    end
    if not chars[i] then break end
    if chars[i].newline then
      from = i + 1
    else
      from = i
      while chars[from] and chars[from].space do
        from = from + 1
      end
    end
  until false
  return #lines + 1
end

return M
