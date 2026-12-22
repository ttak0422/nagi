local api = vim.api
local preview = require('nagi.preview')
local ns = api.nvim_create_namespace('nagi.markdown')
local previews = api.nvim_create_namespace('nagi.preview')

local View = {}
View.__index = View

-- Keep matching extmarks in place. Text edits can move marks from the first
-- changed row onward, so only reuse positions that still match the buffer.
function View:mark(row, col, opts)
  local index = self.used + 1
  self.used = index
  local prev = self.marks[index]
  if prev and prev.row == row and prev.col == col and vim.deep_equal(prev.opts, opts) then
    if not self.changed then
      return
    end
    local pos = api.nvim_buf_get_extmark_by_id(self.buf, self.ns, prev.id, { details = true })
    if
      pos[1] == row
      and pos[2] == col
      and pos[3].end_row == (opts.end_row or (opts.end_col and row))
      and pos[3].end_col == opts.end_col
    then
      return
    end
  end
  opts.id = prev and prev.id
  local id = api.nvim_buf_set_extmark(self.buf, self.ns, row, col, opts)
  opts.id = nil
  self.marks[index] = { row = row, col = col, opts = opts, id = id }
end

-- Fit in logical points before rounding to whole cells. The renderer clips
-- the last fractional cell to the original or requested width.
function View:fit_image(image, columns, rows)
  local width = image.requested_width or math.min(image.width, image.pixels or image.width)
  local scale = math.min(width / image.width,
    columns * self.cell_width / image.width, rows * self.cell_height / image.height)
  return math.max(1, math.ceil(image.width * scale / self.cell_width - 1e-9)),
    math.max(1, math.ceil(image.height * scale / self.cell_height - 1e-9))
end

function View:finish()
  for i = #self.marks, self.used + 1, -1 do
    api.nvim_buf_del_extmark(self.buf, self.ns, self.marks[i].id)
    self.marks[i] = nil
  end
end

function View:decorate(row, col, opts)
  opts.priority = opts.priority or 210
  self:mark(row, col, opts)
end

function View:replace(row, col, stop, text, group)
  self:decorate(row, col, {
    end_col = stop,
    conceal = '',
    virt_text = { { text, group } },
    virt_text_pos = 'inline',
  })
end

-- Nagi puts virtual rows below their source line. Only scroll while the
-- next buffer line in the requested direction is still outside this split.
function View:scroll_key(down)
  local line = vim.fn.line('.')
  if down and line < vim.fn.line('w$') or not down and line > vim.fn.line('w0') then return end
  if vim.wo.diff or vim.fn.foldclosed(line) >= 0 then return end

  local anchor = down and line - 1 or line - 2
  if anchor < 0 then return end
  local function has_rows(ns)
    return #api.nvim_buf_get_extmarks(self.buf, ns, { anchor, 0 }, { anchor, -1 },
      { type = 'virt_lines', limit = 1 }) > 0
  end
  if not has_rows(self.media) and not has_rows(self.ns) then return end

  -- At EOF there is no following line to signal that the whole preview fits.
  if down and line == api.nvim_buf_line_count(self.buf) then
    local remaining = api.nvim_win_text_height(self.win, { start_row = anchor, start_vcol = 0 })
    if remaining.all <= self.height - vim.fn.winline() + 1 then return end
  end
  local amount = tonumber(vim.opt.mousescroll:get().ver) or 3
  if amount > 0 then return amount .. (down and '<C-e>' or '<C-y>') end
end

function View:clear()
  for _, item in ipairs(self.blocks) do
    preview.release(item)
  end
  api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  api.nvim_buf_clear_namespace(self.buf, self.media, 0, -1)
end

-- Scope layout to the window only when a document has multiple views.
function View.new(buf, win, split)
  local text, media = ns, previews
  if split then
    text = api.nvim_create_namespace('nagi.markdown.' .. win)
    media = api.nvim_create_namespace('nagi.preview.' .. win)
    api.nvim__ns_set(text, { wins = { win } })
    api.nvim__ns_set(media, { wins = { win } })
  end
  return setmetatable({ buf = buf, win = win, ns = text, media = media, split = split, marks = {}, blocks = {} }, View)
end

-- Keep a margin around the viewport so small scrolls can reuse the same marks.
function View:prepare(win, metrics, count, refresh, changed)
  local info = vim.fn.getwininfo(win)[1]
  local width = math.max(1, info.width - info.textoff)
  local scale = nagi._window_scale and nagi._window_scale(win, metrics.points) or 1
  local cw, ch = metrics.width * scale, metrics.height * scale
  local points = metrics.points * scale
  local top = info.topline - 1
  local bottom = math.min(count, math.max(info.botline, top + info.height))
  if not refresh and width == self.width and info.height == self.height
    and cw == self.cell_width and ch == self.cell_height and points == self.points
    and top >= self.first and bottom <= self.stop then
    return false
  end
  local margin = math.max(16, info.height)
  self.height, self.cell_width, self.cell_height = info.height, cw, ch
  self.points = points
  self.width, self.changed, self.used = width, changed, 0
  self.first, self.stop = math.max(0, top - margin), math.min(count, bottom + margin)
  self.indents = {}
  return true
end

return View
