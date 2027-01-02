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
  -- An HTML viewport can scroll. A height constraint must not shrink its text.
  local scale = math.min(width, columns * self.cell_width) / image.width
  if image.kind ~= 'html' then scale = math.min(scale, rows * self.cell_height / image.height) end
  return math.max(1, math.ceil(image.width * scale / self.cell_width - 1e-9)),
    math.max(1, math.min(rows, math.ceil(image.height * scale / self.cell_height - 1e-9)))
end

local function finish_marks(self)
  for i = #self.marks, self.used + 1, -1 do
    api.nvim_buf_del_extmark(self.buf, self.ns, self.marks[i].id)
    self.marks[i] = nil
  end
end

function View:decorate(row, col, opts)
  opts.priority = opts.priority or 210
  local wrap = self.wraps[row]
  if wrap and opts.virt_text_pos == 'inline' then
    wrap.inline[#wrap.inline + 1] = { col = col, opts = opts }
  else
    self:mark(row, col, opts)
  end
end

function View:replace(row, col, stop, text, group)
  self:decorate(row, col, {
    end_col = stop,
    conceal = '',
    virt_text = { { text, group } },
    virt_text_pos = 'inline',
  })
end

-- Neovim cannot put a cursor on virtual lines. When visiting a continuation,
-- put that slice on the source row, with all earlier slices above it. Keep
-- the ordinary inline marks for the first slice so mouse and horizontal
-- movement still use Neovim's source columns there.
local function draw_wrap(wrap, active)
  local row = wrap.row
  wrap.used, wrap.active = 0, active
  if not active then
    View.mark(wrap, row, 0, { virt_lines = wrap.lines })
    for _, mark in ipairs(wrap.inline) do View.mark(wrap, row, mark.col, mark.opts) end
  else
    local above, below = { wrap.first }, {}
    for i = 1, active.index - 1 do above[#above + 1] = wrap.lines[i] end
    for i = active.index + 1, #wrap.lines do below[#below + 1] = wrap.lines[i] end
    View.mark(wrap, row, 0, {
      end_col = wrap.length, conceal = '', priority = 212,
      virt_text = { { (' '):rep(active.x) } }, virt_text_pos = 'inline',
      virt_lines = above, virt_lines_above = true,
    })
    View.mark(wrap, row, 0, {
      virt_text = wrap.lines[active.index], virt_text_win_col = 0, hl_mode = 'combine',
      priority = 210, virt_lines = below,
    })
  end
  finish_marks(wrap)
  wrap.changed = false
end

function View:finish()
  finish_marks(self)
  local line, col = unpack(api.nvim_win_get_cursor(self.win))
  for row, wrap in pairs(self.wraps) do
    local old = self.old_wraps[row]
    self.old_wraps[row] = nil
    wrap.row, wrap.buf, wrap.ns, wrap.changed = row, self.buf, self.ns, self.changed
    wrap.marks = old and old.marks or {}
    local active = row == line - 1 and wrap.positions[col] or nil
    if active then
      self.projected = wrap
      -- Scrolling past the layout margin can rebuild the active row.
      if old and old.active and not self.changed and old.target == col then
        wrap.target, wrap.goal = col, old.goal
      end
    end
    draw_wrap(wrap, active)
  end
  for _, old in pairs(self.old_wraps) do
    old.used = 0
    finish_marks(old)
  end
  self.old_wraps = nil
end

-- Report the change in virtual lines above this source row. Only the GUI
-- knows which row anchored its last frame, before Neovim moved the cursor.
local function move_anchor(view, wrap, active)
  local shift = (active and active.index or 0) - (wrap.active and wrap.active.index or 0)
  if shift ~= 0 and vim.g.nagi then
    vim.rpcnotify(1, 'nagi_table_anchor', view.win, wrap.row, shift)
  end
  draw_wrap(wrap, active)
end

-- Moving inside a table only changes which slices surround the cursor.
-- Reuse the measured cells without parsing or laying out the document.
function View:move_cursor(goal)
  if not next(self.wraps) then return end
  local line, col = unpack(api.nvim_win_get_cursor(self.win))
  local wrap, old = self.wraps[line - 1], self.projected
  local active = wrap and wrap.positions[col]
  -- The mapping supplies a screen column. A later horizontal motion sets
  -- curswant from the concealed source instead, even within the same slice.
  if active and (goal or old ~= wrap or wrap.target ~= col) then
    wrap.target, wrap.goal = col, goal
  end
  if active == (old and old.active) then return end
  local pos = vim.fn.winsaveview()
  local previous = old and old.active.index or 0
  if old and (old ~= wrap or not active) then move_anchor(self, old) end
  if active then move_anchor(self, wrap, active) end
  self.projected = active and wrap or nil
  -- When the first visible row is a continuation, topfill counts the
  -- virtual lines above topline. Keep that row stable as the anchor moves.
  if pos.topline == line then
    local current = active and active.index or 0
    pos.topfill = math.max(0, math.min(self.height - 1, pos.topfill + current - (old == wrap and previous or 0)))
  elseif active and pos.topline == line + 1 then
    pos.topline, pos.topfill = line, math.max(0, pos.topfill - 1)
  elseif old and pos.topline == old.row + 1 and line == pos.topline + 1 and previous > pos.topfill then
    pos.topline, pos.topfill = line, math.min(self.height - 1, pos.topfill + 1)
  end
  vim.fn.winrestview(pos)
  return old ~= self.projected and (old and old.has_media or active and wrap.has_media)
end

-- Fitted rows already occupy one screen line. Native gj/gk would translate
-- the desired column through the hidden Markdown on both sides of the move.
local function table_step(view, pos, down, screen, want)
  local other = down and pos.lnum or pos.lnum - 2
  local leaving = not view.table_rows[other]
  -- With nowrap, moving to a late source byte can also pan the window.
  -- A short line (usually a blank) normally undoes that pan on its own.
  local restore_left = leaving and pos.leftcol > 0 and want < view.width
  if not screen and not restore_left and want == pos.curswant then return end
  if other < 0 or other >= api.nvim_buf_line_count(view.buf) then return end
  local keys = down and 'j' or 'k'
  if not down and leaving and screen and want ~= vim.v.maxcol then
    -- Approach wrapped prose on its last display line, as gk would.
    local height = api.nvim_win_text_height(view.win, { start_row = other, end_row = other, start_vcol = 0 })
    if height.all > 1 then keys = keys .. (height.all - 1) .. 'gj' end
  end
  if want ~= pos.curswant then
    keys = ('<Cmd>call winrestview({"curswant":%d})<CR>'):format(want) .. keys
  end
  if restore_left then keys = keys .. '<Cmd>call winrestview({"leftcol":0})<CR>' end
  return view:scroll_key(down) or keys
end

-- Use the nearest real character in the next displayed row. A <Cmd>
-- mapping runs after expression evaluation, when cursor changes persist.
function View:table_key(down, screen)
  if not next(self.table_rows) or vim.wo.diff then return end
  local pos = vim.fn.winsaveview()
  local row, step = pos.lnum - 1, down and 1 or -1
  local source = self.table_rows[row]
  if not source and not self.table_rows[row + step] then return end
  if vim.fn.foldclosed(pos.lnum) >= 0 then return end
  local wrap = self.wraps[row]
  local active = wrap and wrap.positions[pos.col]
  -- Keep the table's screen goal separate from Neovim's native target.
  -- An explicit horizontal move on a continuation replaces both.
  local goal, want = pos.curswant, pos.curswant
  if active then
    goal = wrap.target == pos.col and wrap.goal
    if not goal then goal, want = active.x, active.x end
  end
  local index = (active and active.index or 0) + step
  if not wrap or not wrap[index] then
    if vim.fn.foldclosed(pos.lnum + step) >= 0 then return end
    screen = screen and vim.wo.wrap
    if screen and not source then
      -- gj/gk must finish ordinary wrapped text before entering a table.
      local col = vim.fn.virtcol('.')
      local height = api.nvim_win_text_height(self.win, {
        start_row = row, end_row = row, start_vcol = down and col - 1 or 0, end_vcol = not down and col or nil,
      })
      if height.all > 1 then return end
      -- On the last screen line the desired column still includes the
      -- preceding wraps. Carry only the horizontal offset into the table.
      if want ~= vim.v.maxcol then
        goal = want == col - 1 and math.max(0, vim.fn.wincol() - 1 - self.textoff) or want % self.width
        want = goal
      end
    end
    local target = self.wraps[row + step] or wrap and wrap.neighbors[step]
    if not target then return table_step(self, pos, down, screen, want) end
    row, wrap, index = row + step, target, down and 0 or #target
  end
  -- virtcol includes hidden markup. A fully concealed rule has no glyph
  -- to measure, so keep the column from the preceding row.
  if not active and source ~= 'rule' and goal == vim.fn.virtcol('.') - 1 then
    goal = math.max(0, vim.fn.wincol() - 1 - self.textoff)
  end
  local col, distance
  for x, byte in pairs(wrap[index]) do
    local delta = math.abs(x - goal)
    if not distance or delta < distance or delta == distance and byte < col then
      col, distance = byte, delta
    end
  end
  if not col then return end
  local keys = ('<Cmd>lua nagi._table_move(%d,%d,%d,%d)<CR>'):format(row + 1, col, goal, want)
  -- At the upper scrolloff margin Neovim can recenter the whole source
  -- line. Make room for just one display row before changing the anchor.
  if not down and pos.topline > 1 and vim.wo.scrolloff > 0 and vim.fn.winline() == vim.wo.scrolloff + 1 then
    return '<C-y>' .. keys
  end
  return keys
end

-- Nagi puts virtual rows below their source line. Only scroll while the
-- next buffer line in the requested direction is still outside this split.
function View:scroll_key(down)
  local line = vim.fn.line('.')
  if down and line < vim.fn.line('w$') or not down and line > vim.fn.line('w0') then return end
  if vim.wo.diff or vim.fn.foldclosed(line) >= 0 then return end

  local anchor = down and line - 1 or line - 2
  if anchor < 0 or self.wraps[anchor] then return end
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
  local amount = tonumber(vim.o.mousescroll:match('ver:(%d+)')) or 3
  if amount > 0 then return amount .. (down and '<C-e>' or '<C-y>') end
end

local function clear_marks(self)
  api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
  api.nvim_buf_clear_namespace(self.buf, self.media, 0, -1)
  self.marks, self.displayed, self.needs_layout = {}, false, true
  self.wraps, self.table_rows, self.projected = {}, {}, nil
end

function View:clear()
  for _, item in ipairs(self.blocks) do
    preview.release(item)
  end
  self.blocks = {}
  clear_marks(self)
end

-- Changing namespace invalidates the marks, but the images are still usable.
function View:scope(split)
  if self.ns then clear_marks(self) end
  self.ns, self.media, self.split = ns, previews, split
  if split then
    self.ns = api.nvim_create_namespace('nagi.markdown.' .. self.win)
    self.media = api.nvim_create_namespace('nagi.preview.' .. self.win)
    api.nvim__ns_set(self.ns, { wins = { self.win } })
    api.nvim__ns_set(self.media, { wins = { self.win } })
  end
end

function View.new(buf, win, split)
  local view = setmetatable({ buf = buf, win = win, marks = {}, blocks = {} }, View)
  view:scope(split)
  return view
end

-- Keep a margin around the viewport so small scrolls can reuse the same marks.
function View:prepare(win, metrics, count, refresh, changed, editing)
  self.tab, self.last_used = api.nvim_get_current_tabpage(), vim.uv.hrtime()
  local info = vim.fn.getwininfo(win)[1]
  local width = math.max(1, info.width - info.textoff)
  local scale = nagi._window_scale and nagi._window_scale(win, metrics.points) or 1
  local cw, ch = metrics.width * scale, metrics.height * scale
  local points = metrics.points * scale
  local top = info.topline - 1
  local bottom = math.min(count, math.max(info.botline, top + info.height))
  if not refresh and not self.needs_layout and self.editing == editing
    and width == self.width and info.height == self.height
    and cw == self.cell_width and ch == self.cell_height and points == self.points
    and top >= self.first and bottom <= self.stop then
    return false
  end
  local margin = math.max(16, info.height)
  self.needs_layout = false
  self.editing = editing
  self.height, self.cell_width, self.cell_height = info.height, cw, ch
  self.textoff = info.textoff
  self.points = points
  self.width, self.changed, self.used = width, changed, 0
  self.first, self.stop = math.max(0, top - margin), math.min(count, bottom + margin)
  self.indents, self.table_rows, self.projected = {}, {}, nil
  self.old_wraps, self.wraps = self.wraps or {}, {}
  return true
end

return View
