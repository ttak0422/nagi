local api = vim.api
local width = vim.fn.strdisplaywidth
local M = {}

-- Both halves must shape the same text. Keep default-priority (4096)
-- overlays such as Visual whitespace markers from splitting either half.
local heading_priority = 4097

function M.collect(view, headings, node, row, last, editing)
  local buf = view.buf
  if node:type() == 'atx_heading' then
    if row == editing then return end
    local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
    local pad, prefix, spaces, text = line:match('^( *)(#+)( +)(.+)$')
    if prefix and #prefix <= 6 and not line:find('\t') then
      text = vim.trim((text:gsub('%s+#+%s*$', '')))
      if width(text) > 0 then
        local indent = #pad + #prefix + #spaces
        view.indents[row + 1] = indent
        headings[row] =
          { level = #prefix, text = text, indent = indent, cover = width(line), hidden = {}, spans = {} }
      end
    end
  elseif not editing or editing < row or editing > last then
    local level = node:named_child(1):type() == 'setext_h1_underline' and 1 or 2
    local lines = api.nvim_buf_get_lines(buf, row, last + 1, false)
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
end

-- Heading overlays are virtual text: they do not inherit inline extmarks.
-- Split only at syntax boundaries, keeping byte offsets for multibyte titles.
function M.draw(view, row, h)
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
      view:decorate(row, span[1], { end_col = span[2], hl_group = span[3] })
    end
    return
  end
  local extra = math.min(view.width - w, math.max(w - h.indent, h.cover - w))
  local padding = (' '):rep(extra)
  append(padding, {})
  -- Overlays do not advance EOL. Reserve the enlarged title's trailing cells
  -- before other annotations without affecting cursor positions or wrapping.
  view:decorate(row, 0, {
    virt_text = { { padding } },
    virt_text_pos = 'eol',
    priority = 0,
  })
  -- Let Neovim identify selected cells on the source row.
  local opts = { virt_text_pos = 'overlay', virt_text = top, priority = heading_priority, hl_mode = 'combine' }
  if h.underline then
    view:decorate(row + 1, 0, { virt_text_pos = 'overlay', virt_text = bottom, priority = heading_priority })
  else
    opts.virt_lines = { bottom }
  end
  view:decorate(row, 0, opts)
end

return M
