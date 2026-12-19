-- Restore window-local conceal settings when leaving the preview.
local api = vim.api
local ns = api.nvim_create_namespace('nagi.markdown')
local buffers = {}
local layout = require('nagi.layout')
local code_view

-- Scope the extra injection patterns to buffers with preview enabled.
vim.treesitter.query.add_predicate('nagi-preview?', function(_, _, buf)
  return buffers[buf] ~= nil
end)

-- Neovim already injects diff. Only supply the optional language after "diff".
vim.treesitter.query.add_directive('nagi-diff-language!', function(match, _, buf, args, metadata)
  local tree = buffers[buf].parser:trees()[1]
  if not tree then
    return
  end
  local row, col = match[args[2]][1]:start()
  local node = tree:root():named_descendant_for_range(row, col, row, col)
  while node and node:type() ~= 'fenced_code_block' do
    node = node:parent()
  end
  local info = node and node:field('info_string')[1]
  if not info then
    return
  end
  local lang = vim.treesitter.get_node_text(info, buf):match('^diff%s+([%w_+%.%-]+)')
  if lang and lang ~= 'diff' then
    metadata['injection.language'] = lang
  end
end)

local previews = api.nvim_create_namespace('nagi.preview')
local preview = require('nagi.preview')

local function editing_row(buf)
  if api.nvim_get_current_buf() ~= buf or not api.nvim_get_mode().mode:match('^[iR]') then
    return
  end
  return api.nvim_win_get_cursor(0)[1] - 1
end

-- Initial native grid before the first frame reports the applied font.
local cell_width, cell_height, base_points = 10, 21, 16

local function measure(item)
  local view = item.view
  if item.kind == 'image' then
    item.columns, item.rows = view:fit_image(item, view.width, item.inline and 1 or view.height)
    item.columns = math.max(#tostring(item.id), item.columns)
  elseif item.inline then
    item.columns = math.max(#tostring(item.id), math.min(80, math.ceil(2 * item.width / item.height)))
  elseif item.kind ~= 'mermaid' then
    item.columns = math.max(8, math.min(80, math.ceil(item.width / 9)))
  end
end

local function display(buf, view)
  local state = buffers[buf]
  if not state or state.tick ~= api.nvim_buf_get_changedtick(buf) then
    return
  end
  local width, previews = view.width, view.media
  if view.displayed then
    api.nvim_buf_clear_namespace(buf, previews, 0, -1)
  end
  view.displayed = #view.blocks > 0
  local editing = editing_row(buf)
  for _, item in ipairs(view.blocks) do
    if
      item.width
      and item.table_row ~= 'editing'
      and not (editing and editing >= item.first and editing <= item.last)
    then
      local columns = math.max(1, math.min(width, item.columns))
      local rows = item.rows or item.inline and 1
        or math.max(
          item.last - item.first + 1,
          math.min(24, math.ceil(item.height / 20 * math.min(1, columns * 10 / item.width)))
        )
      local function slice(index)
        local key = (item.inline or rows == 1) and tostring(item.id) or ('%d:%d:%d'):format(item.id, index, rows)
        return { { key .. string.rep(' ', math.max(0, columns - #key)), 'NagiPreview' } }
      end
      if item.inline then
        api.nvim_buf_set_extmark(buf, previews, item.first, item.col, {
          end_col = item.stop,
          conceal = '',
          virt_text = item.table_slice and { item.table_slice } or slice(0),
          virt_text_pos = 'inline',
          priority = 65535,
        })
      else
        -- Cover trailing annotations without changing the width of the image.
        local padding = width > columns and { string.rep(' ', width - columns), 'Normal' }
        for line = item.first, item.last do
          local extra = {}
          if line == item.last then
            for index = line - item.first + 1, rows - 1 do
              extra[#extra + 1] = slice(index)
            end
          end
          local overlay = slice(line - item.first)
          if padding then
            overlay[2] = padding
          end
          api.nvim_buf_set_extmark(buf, previews, line, 0, {
            virt_text = overlay,
            virt_text_pos = 'overlay',
            virt_lines = extra,
            priority = 65535,
          })
        end
      end
    end
  end
end

local update

local function ready(item)
  measure(item)
  if item.table_row == 'preview' then
    update(item.buf, true)
  else
    display(item.buf, item.view)
  end
end

local function normal_bg()
  return api.nvim_get_hl(0, { name = 'Normal', link = false }).bg or -1
end

-- Relative links always belong to the document. A leading slash selects
-- the workspace root, or the filesystem root outside a workspace.
local function image_resolver(buf)
  local name = api.nvim_buf_get_name(buf)
  local dir = name == '' and vim.fn.getcwd() or vim.fs.dirname(name)
  local root
  return function(path)
    if path:sub(1, 1) ~= '/' then
      path = vim.fs.joinpath(dir, path)
    elseif name ~= '' then
      if root == nil then
        root = vim.fs.root(dir, { { '.track', '.obsidian', '.git' } }) or false
      end
      if root then
        path = vim.fs.joinpath(root, path:sub(2))
      end
    end
    return vim.fs.normalize(path, { expand_env = false })
  end
end

local function update_blocks(buf, state, view, root)
  local resolve_image = image_resolver(buf)
  local old, blocks = view.blocks, {}
  -- Match existing previews by content even when lines move.
  local reuse = {}
  for index = #old, 1, -1 do
    local prev = old[index]
    local bucket = reuse[prev.source] or {}
    bucket[#bucket + 1] = prev
    reuse[prev.source] = bucket
  end
  state.dark, state.bg = vim.o.background == 'dark', normal_bg()
  local editing = editing_row(buf)
  state.editing = editing
  local function add(kind, source, first, last, col, stop, pixels)
    if last < view.first or first >= view.stop or #blocks >= 64 or #source > 32768 or source == '' then
      return
    end
    local item
    local bucket = reuse[source]
    for i = bucket and #bucket or 0, 1, -1 do
      local prev = bucket[i]
      if
        prev.kind == kind
        and prev.pixels == pixels
        and prev.inline == (col ~= nil)
        and (kind == 'image' or (prev.dark == state.dark and prev.bg == state.bg))
      then
        item = table.remove(bucket, i)
        break
      end
    end
    if not item then
      if editing and editing >= first and editing <= last then
        return
      end
      item = { buf = buf, view = view, kind = kind, source = source, dark = state.dark, bg = state.bg, columns = 80 }
      item.pixels = pixels
      preview.enqueue(item, ready)
    end
    item.first, item.last, item.col, item.stop = first, last, col, stop
    item.table_slice = nil
    item.inline = col ~= nil
    if item.width then measure(item) end
    blocks[#blocks + 1] = item
    return item
  end

  layout.apply(
    buf,
    view,
    state.parser,
    root,
    editing,
    view.indents,
    function(node, text, row, col, last, stop, path)
      local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      local standalone = not line:sub(1, col):find('%S')
        and not api.nvim_buf_get_lines(buf, last, last + 1, false)[1]:sub(stop + 1):find('%S')
      if node:type() == 'image' then
        local pixels = tonumber(text:match('^!%[[^%]]*|(%d+)%]') or text:match('^!%[(%d+)%]'))
        if pixels and (pixels < 1 or pixels > 2147483647) then pixels = nil end
        if not path then
          return
        end
        path = path:gsub('^<(.*)>$', '%1')
        if path:lower():match('^https://') then
          if vim.env.NAGI_REMOTE_IMAGES ~= '1' then
            return
          end
        elseif path:match('^%a[%w+.-]*:') or path:match('^//') then
          return
        else
          path = vim.uri_decode(path)
          if path:find('%z') then
            return
          end
          path = resolve_image(path)
        end
        if standalone then
          return add('image', path, row, last, nil, nil, pixels)
        elseif row == last then
          return add('image', path, row, last, col, stop, pixels)
        end
      elseif text:sub(1, 2) == '$$' and standalone then
        add('math', vim.trim(text:sub(3, -3)), row, last)
      elseif row == last then
        return add('inline', text:gsub('^%$%$?', ''):gsub('%$%$?$', ''), row, last, col, stop)
      end
    end
  )
  for _, node in state.fences:iter_captures(root, buf, view.first, view.stop) do
    local first, col = node:start()
    local last = node:named_child(node:named_child_count() - 1)
    if col == 0 and last:type() == 'fenced_code_block_delimiter' and last:start() > first + 1 then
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
        add(lang, table.concat(lines, '\n'), first, stop)
      end
    end
  end
  for _, bucket in pairs(reuse) do
    for _, item in ipairs(bucket) do
      preview.release(item)
    end
  end
  view.blocks = blocks
  view:finish()
  display(buf, view)
end

local function highlights()
  -- Only add typography. Palette, backgrounds and link colors belong to the editor.
  api.nvim_set_hl(0, 'NagiStrong', { bold = true })
  api.nvim_set_hl(0, 'NagiEmphasis', { italic = true })
  api.nvim_set_hl(0, 'NagiStrike', { strikethrough = true })
  api.nvim_set_hl(0, 'NagiPreview', { nocombine = true })
  local raw = api.nvim_get_hl(0, { name = '@markup.raw.markdown_inline', link = false })
  local shade = vim.o.background == 'dark' and 0x303846 or 0xe9edf2
  api.nvim_set_hl(0, 'NagiInlineCode', { bg = raw.bg or shade })
  api.nvim_set_hl(0, 'NagiTableHeader', { bg = shade, bold = true })
  api.nvim_set_hl(0, 'NagiMetadata', { bg = shade })
  for level = 1, 6 do
    -- A link loses the distinct top/bottom names in the UI highlight metadata.
    local group = '@markup.heading.' .. level .. '.markdown'
    local attrs = api.nvim_get_hl(0, { name = group, link = false })
    for _, part in ipairs({ 'Top', 'Bottom' }) do
      api.nvim_set_hl(0, 'NagiHeading' .. part .. level, attrs)
    end
  end
end

-- A hidden ATX marker is still part of the buffer. Move onto the first
-- visible character, keeping column zero as the target of the next j/k.
local function skip_marker(buf)
  if api.nvim_get_current_buf() ~= buf or api.nvim_get_mode().mode ~= 'n' then
    return
  end
  local state = buffers[buf]
  if not state or state.tick ~= api.nvim_buf_get_changedtick(buf) then
    return
  end
  local row, col = unpack(api.nvim_win_get_cursor(0))
  local view = state.views[api.nvim_get_current_win()]
  local indent = view and view.indents[row]
  if not indent or col >= indent then
    return
  end
  local view = vim.fn.winsaveview()
  view.col, view.curswant = indent, 0
  vim.fn.winrestview(view)
end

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
  local scale = math.min(1, (image.pixels or image.width) / image.width,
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

local function clear_view(buf, view)
  for _, item in ipairs(view.blocks) do
    preview.release(item)
  end
  api.nvim_buf_clear_namespace(buf, view.ns, 0, -1)
  api.nvim_buf_clear_namespace(buf, view.media, 0, -1)
end

-- Scope layout to the window only when a document has multiple views.
local function new_view(buf, win, split)
  local text, media = ns, previews
  if split then
    text = api.nvim_create_namespace('nagi.markdown.' .. win)
    media = api.nvim_create_namespace('nagi.preview.' .. win)
    api.nvim__ns_set(text, { wins = { win } })
    api.nvim__ns_set(media, { wins = { win } })
  end
  return setmetatable({ buf = buf, ns = text, media = media, split = split, marks = {}, blocks = {} }, View)
end

update = function(buf, force)
  local state = buffers[buf]
  if not state or not api.nvim_buf_is_loaded(buf) then
    return
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  local changed = state.tick ~= tick
  local refresh = force or changed or state.editing ~= editing_row(buf)
  local windows, old, count = vim.fn.win_findbuf(buf), state.views, api.nvim_buf_line_count(buf)
  local tab = api.nvim_get_current_tabpage()
  windows = vim.tbl_filter(function(win)
    return api.nvim_win_get_tabpage(win) == tab
  end, windows)
  local views, ranges = {}, {}
  for _, win in ipairs(windows) do
    local split = #windows > 1
    local view = old[win]
    if view and view.split ~= split then
      clear_view(buf, view)
      view = nil
    end
    view = view or new_view(buf, win, split)
    old[win], views[win] = nil, view
    local info = vim.fn.getwininfo(win)[1]
    local width = math.max(1, info.width - info.textoff)
    local scale = nagi._window_scale and nagi._window_scale(win, base_points) or 1
    local cw, ch = cell_width * scale, cell_height * scale
    local top = info.topline - 1
    local bottom = math.min(count, math.max(info.botline, top + info.height))
    if refresh or width ~= view.width or info.height ~= view.height or cw ~= view.cell_width
      or ch ~= view.cell_height or top < view.first or bottom > view.stop then
      view.height, view.cell_width, view.cell_height = info.height, cw, ch
      local margin = math.max(16, info.height)
      view.width, view.changed, view.used = width, changed, 0
      view.first, view.stop = math.max(0, top - margin), math.min(count, bottom + margin)
      ranges[#ranges + 1] = view
    end
  end
  for _, view in pairs(old) do
    clear_view(buf, view)
  end
  state.views, state.tick = views, tick
  for _, view in ipairs(ranges) do
    view.indents = {}
    local tree = state.parser:parse({ view.first, view.stop })[1]
    update_blocks(buf, state, view, tree:root())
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
  cell_width, cell_height, base_points = width, height, points
  nagi._refresh_metrics()
end

-- A host can replace the Markdown injections with a fence-only query. The
-- cached parser ignores new options, so attach a separate tree for preview
-- in that case. Never replace global queries or edit the host parser.
local function preview_parser(buf)
  local ts = vim.treesitter
  local files = ts.query.get_files('markdown', 'injections')
  local parts = {}
  for _, path in ipairs(files) do
    parts[#parts + 1] = table.concat(vim.fn.readfile(path, 'b'), '\n')
  end
  local injections = table.concat(parts)
  if ts.query.get('markdown', 'injections') == ts.query.parse('markdown', injections) then
    return ts.get_parser(buf, 'markdown')
  end
  return ts._create_parser(buf, 'markdown', { injections = { markdown = injections } })
end

-- Keep fence lines in the grid: each carries one slice of the diagram.
-- Preserve conceal rules outside fences and leave injected languages untouched.
local function preview_highlighter(buf, state)
  local parts = {}
  for _, path in ipairs(vim.treesitter.query.get_files('markdown', 'highlights')) do
    local text = table.concat(vim.fn.readfile(path), '\n')
    parts[#parts + 1] = text:gsub('%b()', function(pattern)
      if not pattern:find('(fenced_code_block', 1, true) then
        return pattern
      end
      return pattern:gsub('%(#set!%s+conceal_lines%s+""%)', ''):gsub('%(#set!%s+conceal%s+""%)', '')
    end)
  end
  local queries = {
    markdown = table.concat(parts, '\n'),
  }
  state.highlighted = vim.treesitter.highlighter.active[buf] ~= nil
  vim.treesitter.stop(buf)
  state.highlighter = vim.treesitter.highlighter.new(state.parser, { queries = queries })
end

local function conceal(state, win)
  if state.windows[win] then
    return
  end
  local opts = vim.wo[win][0]
  state.windows[win] = { opts.conceallevel, opts.concealcursor }
  opts.conceallevel, opts.concealcursor = 2, 'nc'
end

local function restore(state, win)
  local saved = state.windows[win]
  if not saved then
    return
  end
  state.windows[win] = nil
  if not api.nvim_win_is_valid(win) then
    return
  end
  local opts = vim.wo[win][0]
  if opts.conceallevel == 2 then
    opts.conceallevel = saved[1]
  end
  if opts.concealcursor == 'nc' then
    opts.concealcursor = saved[2]
  end
end

local function disable(buf, unloading)
  local state = buffers[buf]
  if not state then
    return
  end
  for _, view in pairs(state.views) do
    clear_view(buf, view)
  end
  for win in pairs(state.windows) do
    restore(state, win)
  end
  buffers[buf] = nil
  if not unloading then
    state.parser:invalidate(true)
  end
  if not unloading and vim.treesitter.highlighter.active[buf] == state.highlighter then
    vim.treesitter.stop(buf)
    if state.highlighted then
      vim.treesitter.start(buf, 'markdown')
    end
  end
  code_view(buf)
  api.nvim_del_augroup_by_id(state.group)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
end

local function enable(buf)
  local parser = preview_parser(buf)
  if not parser then
    return vim.notify('Markdown parser unavailable', vim.log.levels.WARN)
  end
  highlights()
  local group = api.nvim_create_augroup('NagiMarkdown' .. buf, {})
  buffers[buf] = {
    parser = parser,
    group = group,
    views = {},
    windows = {},
    fences = vim.treesitter.query.parse('markdown', '(fenced_code_block) @block'),
  }
  local state = buffers[buf]
  parser:invalidate(true)
  preview_highlighter(buf, state)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    conceal(state, win)
  end
  api.nvim_create_autocmd({ 'BufWinEnter', 'WinEnter' }, {
    group = group,
    buffer = buf,
    callback = function()
      conceal(state, api.nvim_get_current_win())
      schedule_view(buf, state)
    end,
  })
  api.nvim_create_autocmd('BufWinLeave', {
    group = group,
    buffer = buf,
    callback = function()
      restore(state, api.nvim_get_current_win())
      schedule_view(buf, state)
    end,
  })
  code_view(buf, parser, state.fences)
  api.nvim_create_autocmd({ 'VimResized', 'WinResized', 'WinScrolled', 'WinClosed', 'TabEnter' }, {
    group = group,
    callback = function()
      schedule_view(buf, state)
    end,
  })
  api.nvim_create_autocmd('InsertEnter', {
    group = group,
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if buffers[buf] == state then
          update(buf, true)
        end
      end)
    end,
  })
  api.nvim_create_autocmd('CursorMovedI', {
    group = group,
    buffer = buf,
    callback = function()
      local state = buffers[buf]
      if state and state.editing ~= editing_row(buf) then
        update(buf, true)
      end
    end,
  })
  api.nvim_create_autocmd('InsertLeave', {
    group = group,
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if buffers[buf] == state then
          update(buf, true)
        end
      end)
    end,
  })
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'TextChangedP', 'BufEnter' }, {
    group = group,
    buffer = buf,
    callback = function()
      update(buf)
    end,
  })
  api.nvim_create_autocmd({ 'CursorMoved', 'WinEnter' }, {
    group = group,
    buffer = buf,
    callback = function()
      skip_marker(buf)
    end,
  })
  -- :bdelete unloads the buffer but can leave its handle valid indefinitely.
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    buffer = buf,
    callback = function()
      disable(buf, true)
    end,
  })
  update(buf)
end

api.nvim_create_user_command('NagiMarkdown', function()
  local buf = api.nvim_get_current_buf()
  if buffers[buf] then
    vim.b[buf].nagi_markdown_disabled = true
    return disable(buf)
  end
  if vim.bo[buf].filetype ~= 'markdown' then
    return vim.notify('NagiMarkdown requires a Markdown buffer', vim.log.levels.WARN)
  end
  vim.b[buf].nagi_markdown_disabled = nil
  enable(buf)
end, { desc = 'Toggle Markdown preview for this buffer' })

local function refresh_previews()
  for buf, state in pairs(buffers) do
    if (state.dark ~= (vim.o.background == 'dark') or state.bg ~= normal_bg()) and api.nvim_buf_is_loaded(buf) then
      update(buf, true)
    end
  end
end
api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = refresh_previews })

api.nvim_create_autocmd('ColorScheme', {
  callback = function()
    if next(buffers) then
      highlights()
      refresh_previews()
    end
  end,
})

return {
  setup = function(overrides, auto)
    code_view = require('nagi.code')(overrides)
    if not auto then
      return
    end
    api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
      callback = function(ev)
        local buf = ev.buf
        if vim.bo[buf].filetype ~= 'markdown' then
          if buffers[buf] then
            disable(buf)
          end
          return
        end
        -- Let filetype plugins finish configuring the window and highlighter.
        vim.schedule(function()
          if not api.nvim_buf_is_loaded(buf) or buffers[buf] or vim.b[buf].nagi_markdown_disabled then
            return
          end
          if vim.bo[buf].filetype == 'markdown' and vim.bo[buf].buftype == '' and vim.fn.bufwinid(buf) ~= -1 then
            enable(buf)
          end
        end)
      end,
    })
  end,
}
