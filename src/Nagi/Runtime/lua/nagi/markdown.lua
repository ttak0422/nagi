-- Opt-in per buffer. Restore window-local conceal settings when leaving the preview.
local api = vim.api
local ns = api.nvim_create_namespace('nagi.markdown')
local buffers = {}
local query
local code_view

-- Scope the extra injection patterns to buffers with preview enabled.
vim.treesitter.query.add_predicate('nagi-preview?', function(_, _, buf)
  return buffers[buf] ~= nil
end)

-- Neovim already injects diff. Only supply the optional language after "diff".
vim.treesitter.query.add_directive('nagi-diff-language!', function(match, _, buf, args, metadata)
  local tree = buffers[buf].parser:trees()[1]
  if not tree then return end
  local row, col = match[args[2]][1]:start()
  local node = tree:root():named_descendant_for_range(row, col, row, col)
  while node and node:type() ~= 'fenced_code_block' do node = node:parent() end
  local info = node and node:field('info_string')[1]
  if not info then return end
  local lang = vim.treesitter.get_node_text(info, buf):match('^diff%s+([%w_+%.%-]+)')
  if lang and lang ~= 'diff' then metadata['injection.language'] = lang end
end)

local diagrams = api.nvim_create_namespace('nagi.mermaid')
local pending, active, serial = {}, nil, 0

local function pump()
  if active then return end
  while #pending > 0 do
    local item = table.remove(pending, 1)
    if not item.removed then
      active = item
      vim.rpcnotify(1, 'nagi_mermaid', item.id, item.source, item.dark, item.bg)
      return
    end
  end
end

local function release(item)
  item.removed = true
  if item.width then vim.rpcnotify(1, 'nagi_mermaid_release', item.id) end
end

local function editing_block(buf, state)
  if api.nvim_get_current_buf() ~= buf or not api.nvim_get_mode().mode:match('^[iR]') then return end
  local row = api.nvim_win_get_cursor(0)[1] - 1
  for _, item in ipairs(state.blocks) do
    if row >= item.first and row <= item.last then return item end
  end
end

local function display(buf, resized)
  local state = buffers[buf]
  if not state or state.tick ~= api.nvim_buf_get_changedtick(buf) then return end
  if #state.blocks == 0 and not state.overlay_width then return end
  local width = vim.o.columns
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    width = math.max(width, api.nvim_win_get_width(win))
  end
  if resized and state.overlay_width == width then return end
  state.overlay_width = #state.blocks > 0 and width or nil
  api.nvim_buf_clear_namespace(buf, diagrams, 0, -1)
  state.editing = editing_block(buf, state)
  for _, item in ipairs(state.blocks) do
    if item.width and item ~= state.editing then
      local rows = math.max(item.last - item.first + 1, math.min(24, math.ceil(item.height / 20)))
      local function slice(index)
        local key = ('%d:%d:%d'):format(item.id, index, rows)
        return { { key .. string.rep(' ', item.columns - #key), 'NagiMermaid' } }
      end
      -- Cover trailing annotations without changing the width of the image.
      local padding = width > item.columns and { string.rep(' ', width - item.columns), 'Normal' }
      for line = item.first, item.last do
        local extra = {}
        if line == item.last then
          for index = line - item.first + 1, rows - 1 do extra[#extra + 1] = slice(index) end
        end
        local overlay = slice(line - item.first)
        if padding then overlay[2] = padding end
        api.nvim_buf_set_extmark(buf, diagrams, line, 0, {
          virt_text = overlay, virt_text_pos = 'overlay',
          virt_lines = extra, priority = 65535,
        })
      end
    end
  end
end

function nagi._diagram_ready(id, width, height)
  local item = active
  if not item or item.id ~= id then return end
  active = nil
  if item.removed then
    if width > 0 then vim.rpcnotify(1, 'nagi_mermaid_release', id) end
  elseif width > 0 then
    item.width, item.height = width, height
    display(item.buf)
  else
    vim.notify('Mermaid preview unavailable. Showing source.', vim.log.levels.WARN)
  end
  pump()
end

local function normal_bg()
  return api.nvim_get_hl(0, { name = 'Normal', link = false }).bg or -1
end

local function update_blocks(buf, state, root, layout)
  local old, blocks = state.blocks, {}
  state.dark, state.bg = vim.o.background == 'dark', normal_bg()
  local editing = buf == api.nvim_get_current_buf() and api.nvim_get_mode().mode:match('^[iR]')
  local cursor = api.nvim_win_get_cursor(0)[1] - 1
  for _, node in state.fences:iter_captures(root, buf) do
    local first, col = node:start()
    local last = node:named_child(node:named_child_count() - 1)
    if col == 0 and last:type() == 'fenced_code_block_delimiter' and last:start() > first + 1 then
      local stop = last:start()
      local lang = api.nvim_buf_get_lines(buf, first, first+1, false)[1]:match('^[`~]+%s*(%S+)')
      if layout and lang ~= 'mermaid' then
        -- Inline padding must participate in cursor positioning before redraw.
        for row = first+1, stop-1 do
          api.nvim_buf_set_extmark(buf, ns, row, 0, {
            virt_text = { { '  ', 'NagiCode' } }, virt_text_pos = 'inline', right_gravity = false,
          })
        end
      end
      if lang == 'mermaid' and stop - first < 128 and #blocks < 16 then
        local lines = api.nvim_buf_get_lines(buf, first+1, stop, false)
        local source = table.concat(lines, '\n')
        local dark = state.dark
        local item
        for i, prev in pairs(old) do
          if prev.source == source and prev.dark == dark and prev.bg == state.bg then
            item, old[i] = prev, nil
            break
          end
        end
        if not item and not (editing and first <= cursor and cursor <= stop) and #source <= 32768 then
          serial = serial + 1
          item = { buf = buf, id = serial, source = source, dark = dark, bg = state.bg }
          item.columns = 80
          for _, line in ipairs(lines) do
            item.columns = math.max(item.columns, math.min(512, vim.fn.strdisplaywidth(line)))
          end
          pending[#pending+1] = item
        end
        if item then
          item.first, item.last = first, stop
          blocks[#blocks+1] = item
        end
      end
    end
  end
  for _, item in pairs(old) do release(item) end
  state.blocks = blocks
  display(buf)
  pump()
end

local function highlights()
  api.nvim_set_hl(0, 'NagiMermaid', { nocombine = true })
  for level = 1, 5 do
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
  if api.nvim_get_current_buf() ~= buf or api.nvim_get_mode().mode ~= 'n' then return end
  local state = buffers[buf]
  if not state or state.tick ~= api.nvim_buf_get_changedtick(buf) then return end
  local row, col = unpack(api.nvim_win_get_cursor(0))
  local indent = state.indents[row]
  if not indent or col >= indent then return end
  local view = vim.fn.winsaveview()
  view.col, view.curswant = indent, 0
  vim.fn.winrestview(view)
end

local function update(buf, force)
  local state = buffers[buf]
  if not state or api.nvim_get_current_buf() ~= buf then return end
  local tick = api.nvim_buf_get_changedtick(buf)
  if not force and state.tick == tick then return skip_marker(buf) end

  local tree = state.parser:parse()[1]
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  state.tick, state.indents = tick, {}
  for _, node in query:iter_captures(tree:root(), buf) do
    local row, col = node:start()
    local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
    local prefix, spaces, text = line:match('^(#+)( +)(.+)$')
    if col == 0 and prefix and #prefix <= 5 and not line:find('\t') then
      text = vim.trim((text:gsub('%s+#+%s*$', '')))
      local width = vim.fn.strdisplaywidth(text)
      if width > 0 then
        -- Preserve source column offsets in both halves. The renderer skips
        -- the leading spaces when shaping and maps the cursor into the title.
        local indent = #prefix + #spaces
        state.indents[row + 1] = indent
        local padding = math.max(width, vim.fn.strdisplaywidth(line) - indent - width)
        local label = string.rep(' ', indent) .. text .. string.rep(' ', padding)
        api.nvim_buf_set_extmark(buf, ns, row, 0, {
          virt_text = { { label, 'NagiHeadingTop' .. #prefix } },
          virt_text_pos = 'overlay',
          virt_lines = { { { label, 'NagiHeadingBottom' .. #prefix } } },
          priority = 200,
        })
      end
    end
  end
  update_blocks(buf, state, tree:root(), true)
  skip_marker(buf)
end

-- Keep fence lines in the grid: each carries one slice of the diagram.
-- Preserve conceal rules outside fences and leave injected languages untouched.
local function preview_highlighter(buf, state)
  local parts = {}
  for _, path in ipairs(vim.treesitter.query.get_files('markdown', 'highlights')) do
    local text = table.concat(vim.fn.readfile(path), '\n')
    parts[#parts+1] = text:gsub('%b()', function(pattern)
      if not pattern:find('(fenced_code_block', 1, true) then return pattern end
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
  if state.windows[win] then return end
  local opts = vim.wo[win][0]
  state.windows[win] = { opts.conceallevel, opts.concealcursor }
  opts.conceallevel, opts.concealcursor = 2, 'nc'
end

local function restore(state, win)
  local saved = state.windows[win]
  if not saved then return end
  state.windows[win] = nil
  if not api.nvim_win_is_valid(win) then return end
  local opts = vim.wo[win][0]
  if opts.conceallevel == 2 then opts.conceallevel = saved[1] end
  if opts.concealcursor == 'nc' then opts.concealcursor = saved[2] end
end

local function disable(buf, wiping)
  local state = buffers[buf]
  if not state then return end
  for _, item in ipairs(state.blocks) do release(item) end
  api.nvim_buf_clear_namespace(buf, diagrams, 0, -1)
  for win in pairs(state.windows) do restore(state, win) end
  buffers[buf] = nil
  if not wiping then state.parser:invalidate(true) end
  if not wiping and vim.treesitter.highlighter.active[buf] == state.highlighter then
    vim.treesitter.stop(buf)
    if state.highlighted then vim.treesitter.start(buf, 'markdown') end
  end
  code_view(buf)
  api.nvim_del_augroup_by_id(state.group)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
end

api.nvim_create_user_command('NagiMarkdown', function()
  local buf = api.nvim_get_current_buf()
  if buffers[buf] then return disable(buf) end
  if vim.bo[buf].filetype ~= 'markdown' then
    return vim.notify('NagiMarkdown requires a Markdown buffer', vim.log.levels.WARN)
  end
  local parser = vim.treesitter.get_parser(buf, 'markdown')
  if not parser then return vim.notify('Markdown parser unavailable', vim.log.levels.WARN) end
  query = query or vim.treesitter.query.parse('markdown', '(atx_heading) @heading')
  highlights()
  local group = api.nvim_create_augroup('NagiMarkdown' .. buf, {})
  buffers[buf] = { parser = parser, group = group, blocks = {}, windows = {},
    fences = vim.treesitter.query.parse('markdown', '(fenced_code_block) @block') }
  local state = buffers[buf]
  parser:invalidate(true)
  preview_highlighter(buf, state)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do conceal(state, win) end
  api.nvim_create_autocmd({ 'BufWinEnter', 'WinEnter' }, {
    group = group, buffer = buf, callback = function() conceal(state, api.nvim_get_current_win()) end,
  })
  api.nvim_create_autocmd('BufWinLeave', {
    group = group, buffer = buf, callback = function() restore(state, api.nvim_get_current_win()) end,
  })
  code_view(buf, parser, state.fences)
  api.nvim_create_autocmd({ 'VimResized', 'WinResized' }, {
    group = group, callback = function()
      display(buf, true)
    end,
  })
  api.nvim_create_autocmd('InsertEnter', {
    group = group, buffer = buf, callback = function()
      vim.schedule(function() if buffers[buf] then display(buf) end end)
    end,
  })
  api.nvim_create_autocmd('CursorMovedI', {
    group = group, buffer = buf, callback = function()
      local state = buffers[buf]
      if state and state.editing ~= editing_block(buf, state) then display(buf) end
    end,
  })
  api.nvim_create_autocmd('InsertLeave', {
    group = group, buffer = buf, callback = function()
      vim.schedule(function() if buffers[buf] then update(buf, true) end end)
    end,
  })
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'TextChangedP', 'BufEnter' }, {
    group = group, buffer = buf, callback = function() update(buf) end,
  })
  api.nvim_create_autocmd({ 'CursorMoved', 'WinEnter' }, {
    group = group, buffer = buf, callback = function() skip_marker(buf) end,
  })
  api.nvim_create_autocmd('BufWipeout', {
    group = group, buffer = buf, callback = function() disable(buf, true) end,
  })
  update(buf)
end, { desc = 'Toggle Markdown preview for this buffer' })

local function refresh_diagrams()
  for buf, state in pairs(buffers) do
    if (state.dark ~= (vim.o.background == 'dark') or state.bg ~= normal_bg()) and api.nvim_buf_is_loaded(buf) then
      update_blocks(buf, state, state.parser:parse()[1]:root(), false)
    end
  end
end
api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = refresh_diagrams })

api.nvim_create_autocmd('ColorScheme', { callback = function()
  if next(buffers) then
    highlights()
    refresh_diagrams()
  end
end })

return {
  setup = function(overrides)
    code_view = require('nagi.code')(overrides)
  end,
}
