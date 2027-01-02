-- One preview per buffer, with a layout for each window across tabs.
local api = vim.api
local layout = require('nagi.markdown.layout')
local regions = require('nagi.markdown.regions')
local syntax = require('nagi.markdown.syntax')
local View = require('nagi.markdown.view')
local Media = require('nagi.markdown.media')
local preview = require('nagi.preview')
local code_view
local buffers = {}
syntax.register(buffers)

local function editing_row(win)
  if win == api.nvim_get_current_win() and api.nvim_get_mode().mode:match('^[iRvV\22]') then
    return api.nvim_win_get_cursor(win)[1] - 1
  end
end

local function current_view(win)
  local buf = api.nvim_win_get_buf(win)
  local state = buffers[buf]
  local view = state and state.views[win]
  if not view or state.tick ~= api.nvim_buf_get_changedtick(buf) then return end
  return view, state
end

local function current_media(win)
  if win == 0 then win = api.nvim_get_current_win() end
  local view, state = current_view(win)
  if not view then return end
  local row, col = unpack(api.nvim_win_get_cursor(win))
  return Media.at(view, row - 1, col, editing_row(win) or view.editing), state
end

nagi.markdown = {}

---Return keys to traverse a wrapped table or scroll past a tall preview.
---In a Normal-mode expr mapping, use `nagi.markdown.scroll_key('down') or 'gj'`.
---@param direction 'down'|'up'
---@param screen? boolean Respect ordinary screen wraps near tables (gj/gk). Pass false for j/k.
---@return string|nil keys Nil leaves the motion to the caller, including for counted motions.
function nagi.markdown.scroll_key(direction, screen)
  assert(direction == 'down' or direction == 'up', 'expected down or up')
  if vim.v.count > 0 or api.nvim_get_mode().mode ~= 'n' then return end
  local view = current_view(api.nvim_get_current_win())
  if not view then return end
  local down = direction == 'down'
  return view:table_key(down, screen ~= false) or view:scroll_key(down)
end

-- Place the continuation before Neovim scrolls the source row into view.
-- By CursorMoved, a partially visible row may already have jumped to the top.
function nagi._table_move(line, col, goal, want)
  local view = current_view(api.nvim_get_current_win())
  -- A projected glyph may follow a long concealed URL. Never promote its
  -- source column to the desired column for subsequent native motions.
  vim.fn.winrestview({ lnum = line, col = col, curswant = want })
  if view and view:move_cursor(goal) then Media.display(view, view.editing) end
end

---Identify the rendered Markdown preview under the cursor in the current window.
---@return 'mermaid'|'image'|'math'|'html'|'svg'|nil
function nagi.markdown.media_at_cursor()
  local item = current_media(0)
  return item and (item.kind == 'inline' and 'math' or item.kind)
end

---Open the preview under the cursor, or under the pointer from a mouse mapping.
---@param target? 'mouse'
---@return boolean requested
function nagi.markdown.open_overlay(target)
  if target == 'mouse' then
    local pos = vim.fn.getmousepos()
    if pos.winid == 0 or not current_view(pos.winid) then return false end
    -- Virtual rows and inline previews need the rendered cell, not the buffer position.
    return vim.rpcrequest(1, 'nagi_preview_zoom_at', pos.winid, pos.winrow - 1, pos.wincol - 1)
  end
  assert(target == nil, 'expected mouse or no argument')
  local item = current_media(0)
  if not item then return false end
  vim.rpcnotify(1, 'nagi_preview_zoom', item.id)
  return true
end

api.nvim_create_user_command('NagiMarkdownOverlay', function(opts)
  nagi.markdown.open_overlay(opts.fargs[1])
end, {
  nargs = '?', complete = function() return { 'mouse' } end,
  desc = 'Inspect the Markdown preview under the cursor or mouse pointer',
})

-- Initial native grid before the first frame reports the applied font.
local metrics = { width = 10, height = 21, points = 16 }

local update

local function ready(item, resized, reflow)
  local state = buffers[item.buf]
  if not state or state.tick ~= api.nvim_buf_get_changedtick(item.buf) then return end
  Media.measure(item)
  if item.table_row == 'preview' then
    -- Several cached cells can arrive together. Reflow each affected
    -- buffer once, after all its cells have been measured.
    item.view.needs_layout = true
    if item.view.tab == api.nvim_get_current_tabpage() then
      if reflow then reflow[item.buf] = update else update(item.buf) end
    end
  else
    Media.display(item.view, editing_row(item.view.win), not resized and item or nil)
  end
end

---Current displayed width in logical points. Pass 0 for the current window.
---@param win integer
---@return number|nil
function nagi.markdown.get_media_size(win)
  local item = current_media(win)
  return item and Media.width(item)
end

---Resize the preview under this window's cursor in the document.
---@param win integer
---@param width? number Logical points, or nil to restore automatic sizing.
---@return boolean handled
function nagi.markdown.set_media_size(win, width)
  assert(width == nil or (type(width) == 'number' and width > 0 and width < math.huge),
    'media width must be a positive finite number or nil')
  local item, state = current_media(win)
  if not item then return false end
  if Media.resize(item, state, width) then ready(item, true) end
  return true
end

---Scale the current preview in place, starting at its displayed width.
---@param factor? number Positive multiplier, defaults to 1.1.
---@return boolean handled
function nagi.markdown.zoom(factor)
  if factor == nil then factor = 1.1 end
  assert(type(factor) == 'number' and factor > 0 and factor < math.huge, 'expected a positive zoom factor')
  local width = nagi.markdown.get_media_size(0)
  if not width then return false end
  return nagi.markdown.set_media_size(0, width * factor)
end

api.nvim_create_user_command('NagiMarkdownZoom', function(opts)
  if opts.args == 'reset' then return nagi.markdown.set_media_size(0, nil) end
  local factor
  if opts.args ~= '' then factor = assert(tonumber(opts.args), 'expected a zoom factor or reset') end
  nagi.markdown.zoom(factor)
end, { nargs = '?', desc = 'Scale the Markdown preview in place by a factor, or reset its size' })

local function normal_bg()
  return api.nvim_get_hl(0, { name = 'Normal', link = false }).bg or -1
end

-- A hidden ATX marker is still part of the buffer. Move onto the first
-- visible character, keeping column zero as the target of the next j/k.
local function skip_marker(buf)
  if api.nvim_get_current_buf() ~= buf or api.nvim_get_mode().mode ~= 'n' then
    return
  end
  local state = buffers[buf]
  if not state or state.inline or state.tick ~= api.nvim_buf_get_changedtick(buf) then
    return
  end
  local row, col = unpack(api.nvim_win_get_cursor(0))
  local view = state.views[api.nvim_get_current_win()]
  local indent = view and view.indents[row]
  if not indent or col >= indent then
    return
  end
  local position = vim.fn.winsaveview()
  position.col, position.curswant = indent, 0
  vim.fn.winrestview(position)
end

-- Keep Visual selections rendered outside the source range chosen by layout.
local preview_concealcursor = 'nvc'

local function conceal(state, win)
  local opts = vim.wo[win][0]
  local saved = state.windows[win] or { opts.conceallevel, opts.concealcursor }
  state.windows[win] = saved
  -- Remember changes made by the host so toggling off restores its settings.
  if opts.conceallevel ~= 2 then
    saved[1], opts.conceallevel = opts.conceallevel, 2
  end
  if opts.concealcursor ~= preview_concealcursor then
    saved[2], opts.concealcursor = opts.concealcursor, preview_concealcursor
  end
end

update = function(buf, force)
  local state = buffers[buf]
  if not state or not api.nvim_buf_is_loaded(buf) then
    return
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  local changed = state.tick ~= tick
  local dark, bg = vim.o.background == 'dark', normal_bg()
  local invalid = changed or state.dark ~= dark or state.bg ~= bg
  local refresh = force or invalid
  local windows, old, count = vim.fn.win_findbuf(buf), state.views, api.nvim_buf_line_count(buf)
  local tab = api.nvim_get_current_tabpage()
  -- Extmarks belong to the buffer. A second window needs its own namespace
  -- even when it lives in a different tab.
  local split = #windows > 1
  local views, ranges = {}, {}
  for _, win in ipairs(windows) do
    local view = old[win]
    local visible = api.nvim_win_get_tabpage(win) == tab
    -- Keep hidden windows intact until an edit or theme change invalidates them.
    if visible or (view and not invalid) then
      if visible then conceal(state, win) end
      view = view or View.new(buf, win, split)
      if view.split ~= split then view:scope(split) end
      old[win], views[win] = nil, view
      if not visible then
        if refresh then view.needs_layout = true end
      elseif view:prepare(win, metrics, count, refresh, changed, editing_row(win)) then
        ranges[#ranges + 1] = view
      end
    end
  end
  for _, view in pairs(old) do
    view:clear()
  end
  state.views, state.tick = views, tick
  state.dark, state.bg = dark, bg
  for _, view in ipairs(ranges) do
    layout.apply(view, state, ready)
  end
  preview.pump()
  skip_marker(buf)
end

local function schedule_view(buf, state)
  if state.scheduled then
    return
  end
  state.scheduled = true
  vim.schedule(function()
    state.scheduled = false
    if buffers[buf] == state then
      update(buf)
    end
  end)
end

function nagi._refresh_metrics(win)
  for buf, state in pairs(buffers) do
    if not win or state.views[win] then schedule_view(buf, state) end
  end
end

function nagi._cell_metrics(width, height, points)
  metrics.width, metrics.height, metrics.points = width, height, points
  nagi._refresh_metrics()
end

local function restore(buf, state, win)
  local saved = state.windows[win]
  if not saved then
    return
  end
  state.windows[win] = nil
  if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then
    return
  end
  local opts = vim.wo[win][0]
  if opts.conceallevel == 2 then
    opts.conceallevel = saved[1]
  end
  if opts.concealcursor == preview_concealcursor then
    opts.concealcursor = saved[2]
  end
end

local function disable(buf, unloading)
  local state = buffers[buf]
  if not state then
    return
  end
  for _, view in pairs(state.views) do
    view:clear()
  end
  Media.clear_sizes(buf, state)
  for win in pairs(state.windows) do
    restore(buf, state, win)
  end
  buffers[buf] = nil
  if state.inline then
    if state.unwatch then state.unwatch() end
    regions.clear(buf)
  else
    if not unloading then syntax.detach(buf, state) end
    code_view(buf)
  end
  api.nvim_del_augroup_by_id(state.group)
end

local function enable(buf, parser, inline)
  if not parser then
    return vim.notify('Markdown parser unavailable', vim.log.levels.WARN)
  end
  syntax.highlights()
  local group = api.nvim_create_augroup('NagiMarkdown' .. buf, {})
  buffers[buf] = {
    parser = parser,
    inline = inline,
    group = group,
    views = {},
    sizes = {},
    windows = {},
    fences = vim.treesitter.query.parse('markdown', '(fenced_code_block) @block'),
  }
  local state = buffers[buf]
  if not inline then syntax.attach(buf, state) end
  if not inline then code_view(buf, parser, state.fences) end
  local function on(events, callback)
    api.nvim_create_autocmd(events, { group = group, buffer = buf, callback = callback })
  end
  on('WinNew', function()
    -- A split inherits the preview's options. Copy the original values too.
    local saved = state.windows[vim.fn.win_getid(vim.fn.winnr('#'))]
    if saved then state.windows[api.nvim_get_current_win()] = { unpack(saved) } end
  end)
  on({ 'BufWinEnter', 'WinEnter' }, function()
    conceal(state, api.nvim_get_current_win())
    -- A later host autocmd can change options without firing OptionSet.
    schedule_view(buf, state)
  end)
  -- Replacing a buffer that still has another window skips BufWinLeave.
  on('BufLeave', function()
    local win = api.nvim_get_current_win()
    if not state.views[win] or not state.views[win].split then return end
    vim.schedule(function()
      if buffers[buf] == state and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) ~= buf then
        update(buf)
      end
    end)
  end)
  on('BufWinLeave', function()
    restore(buf, state, api.nvim_get_current_win())
    schedule_view(buf, state)
  end)
  api.nvim_create_autocmd('WinClosed', {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      state.windows[win] = nil
      Media.clear_sizes(buf, state, win)
      if state.views[win] then schedule_view(buf, state) end
    end,
  })
  -- ModeChanged also covers leaving a selection without moving and Insert CTRL-C.
  on({ 'ModeChanged', 'CursorMoved', 'CursorMovedI', 'WinEnter' }, function(ev)
    local win = api.nvim_get_current_win()
    local view = state.views[win]
    if view and view.editing ~= editing_row(win) then
      update(buf)
      if ev.event == 'ModeChanged' and not view.editing then
        -- InsertLeave runs after ModeChanged. Filetype plugins can reset
        -- conceal there, exposing both the source and the preview.
        schedule_view(buf, state)
      end
    elseif ev.event == 'CursorMoved' or ev.event == 'WinEnter' then
      if view and state.tick == api.nvim_buf_get_changedtick(buf) and view:move_cursor() then
        Media.display(view, view.editing)
      end
      skip_marker(buf)
    end
  end)
  if inline then
    -- Plugins can write to a visible window without focusing it. Coalesce
    -- writes and wait for textlock to end before touching any decorations.
    local function changed() schedule_view(buf, state) end
    state.unwatch = parser:register_cbs({ on_bytes = changed })
    on('BufReadPost', changed)
  else
    on({ 'TextChanged', 'TextChangedI', 'TextChangedP' }, function()
      update(buf)
    end)
  end
  on('BufEnter', function()
    if not state.views[api.nvim_get_current_win()] or state.tick ~= api.nvim_buf_get_changedtick(buf) then
      update(buf)
    end
  end)
  -- :bdelete unloads the buffer but can leave its handle valid indefinitely.
  on('BufUnload', function()
    disable(buf, true)
  end)
  update(buf)
end

-- A tab change or scroll should not visit every open Markdown document.
api.nvim_create_autocmd({ 'VimResized', 'WinResized', 'WinScrolled', 'TabEnter' }, {
  callback = function(ev)
    if not next(buffers) then return end
    local entering = ev.event == 'TabEnter'
    local seen = {}
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      local buf = api.nvim_win_get_buf(win)
      local state = buffers[buf]
      if state and not seen[buf] then
        seen[buf] = true
        -- Restore existing views before redraw. :tabnew can briefly show the
        -- old buffer in a new window before opening the requested document.
        if entering and state.views[win] then update(buf) else schedule_view(buf, state) end
      end
    end
    if entering then preview.pump() end
  end,
})

api.nvim_create_user_command('NagiMarkdown', function()
  local buf = api.nvim_get_current_buf()
  if buffers[buf] and buffers[buf].inline then
    return vim.notify('Disable NagiInline first', vim.log.levels.WARN)
  end
  if buffers[buf] then
    vim.b[buf].nagi_markdown_disabled = true
    return disable(buf)
  end
  if vim.bo[buf].filetype ~= 'markdown' then
    return vim.notify('NagiMarkdown requires a Markdown buffer', vim.log.levels.WARN)
  end
  vim.b[buf].nagi_markdown_disabled = nil
  enable(buf, syntax.parser(buf))
end, { desc = 'Toggle Markdown preview for this buffer' })

---Preview closed fences in a host buffer, or replace the set of rendered
---regions. Line ranges are zero-based, end-exclusive. An empty list disables.
---@param buf integer Use 0 for the current buffer.
---@param ranges? {start_row:integer,end_row:integer,filetype:string}|{start_row:integer,end_row:integer,filetype:string}[]
function nagi.render(buf, ranges)
  if buf == 0 then buf = api.nvim_get_current_buf() end
  assert(api.nvim_buf_is_loaded(buf), 'expected a loaded buffer')
  local state = buffers[buf]
  ranges = regions.validate(buf, ranges)
  if ranges and #ranges == 0 then
    if state and state.inline then disable(buf) end
    return
  end
  assert(vim.bo[buf].buftype ~= 'terminal', 'terminal buffers do not preserve Markdown source lines')
  assert(not state or state.inline, 'disable NagiMarkdown first')
  if not state then return enable(buf, regions.parser(buf), regions.set(buf, ranges)) end
  if not ranges and state.inline.all then return end
  state.inline = regions.set(buf, ranges)
  update(buf, true)
end

api.nvim_create_user_command('NagiInline', function(opts)
  local buf = api.nvim_get_current_buf()
  local ranges
  if opts.range > 0 then
    ranges = { start_row = opts.line1 - 1, end_row = opts.line2, filetype = opts.args ~= '' and opts.args or 'fences' }
  elseif opts.args ~= '' then
    return vim.notify('Specify a line range for a filetype', vim.log.levels.WARN)
  elseif buffers[buf] and buffers[buf].inline then
    ranges = {}
  end
  local ok, err = pcall(nagi.render, buf, ranges)
  if not ok then vim.notify(err, vim.log.levels.WARN) end
end, {
  range = true, nargs = '?', desc = 'Toggle fenced previews or render a line range',
  complete = function() return { 'fences', 'markdown', 'mermaid', 'math', 'html', 'svg' } end,
})

local function refresh_previews()
  local dark, bg = vim.o.background == 'dark', normal_bg()
  for buf, state in pairs(buffers) do
    if state.dark ~= dark or state.bg ~= bg then
      update(buf, true)
    end
  end
end
api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = refresh_previews })

-- A host may reset conceal or change the available text width after attaching
-- the preview. Recheck the window after its option changes have settled.
api.nvim_create_autocmd('OptionSet', {
  pattern = {
    'conceallevel', 'concealcursor', 'number', 'relativenumber', 'numberwidth',
    'signcolumn', 'foldcolumn', 'statuscolumn',
  },
  callback = function()
    local buf = api.nvim_get_current_buf()
    local state = buffers[buf]
    if state and state.views[api.nvim_get_current_win()] then schedule_view(buf, state) end
  end,
})

api.nvim_create_autocmd('ColorScheme', {
  callback = function()
    if next(buffers) then
      syntax.highlights()
      refresh_previews()
    end
  end,
})

return {
  setup = function(overrides, options)
    options = options or {}
    code_view = require('nagi.markdown.code')(overrides, editing_row)
    api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
      callback = function(ev)
        local buf = ev.buf
        if buffers[buf] and buffers[buf].inline then return end
        if vim.bo[buf].filetype ~= 'markdown' then
          if buffers[buf] then
            disable(buf)
          end
          return
        end
        if not options.markdown_auto then return end
        -- Let filetype plugins finish configuring the window and highlighter.
        vim.schedule(function()
          if not options.markdown_auto or not api.nvim_buf_is_loaded(buf) or buffers[buf] or vim.b[buf].nagi_markdown_disabled then
            return
          end
          if vim.bo[buf].filetype == 'markdown' and vim.bo[buf].buftype == '' and vim.fn.bufwinid(buf) ~= -1 then
            enable(buf, syntax.parser(buf))
          end
        end)
      end,
    })
  end,
}
