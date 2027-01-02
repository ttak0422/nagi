-- Run as the init file so the check observes what user configuration sees.
local identified = vim.g.nagi == true
local options_ready, options_error = pcall(function()
  local g = nagi.g
  local initial = g.scroll_easing
  g.scroll_easing = 'spring'
  assert(g.scroll_easing == 'spring')
  g.scroll_easing = 'ease-out'
  assert(g.scroll_easing == 'ease-out')
  local function check_curve(name)
    local points = { 0.22, 1, 0.36, 1 }
    g[name] = points
    points[1] = 1
    g[name][2] = 0
    assert(vim.deep_equal(g[name], { 0.22, 1, 0.36, 1 }))
  end
  check_curve('scroll_easing')
  g.scroll_easing = nil
  assert(vim.deep_equal(g.scroll_easing, initial))
  local smear, duration, easing = g.cursor_smear, g.cursor_duration, g.cursor_easing
  g.cursor_smear = not smear
  g.cursor_duration = 0
  g.cursor_easing = 'spring'
  assert(g.cursor_smear ~= smear and g.cursor_duration == 0 and g.cursor_easing == 'spring')
  check_curve('cursor_easing')
  g.cursor_easing = 'scroll'
  assert(g.cursor_easing == 'scroll' and vim.deep_equal(g.scroll_easing, initial))
  g.cursor_easing = 'linear'
  g.cursor_smear, g.cursor_duration, g.cursor_easing = nil, nil, nil
  assert(g.cursor_smear == smear and g.cursor_duration == duration and vim.deep_equal(g.cursor_easing, easing))
  local crt = g.crt_enabled
  g.crt_chroma = 0.75
  vim.cmd.NagiToggleCrt()
  assert(g.crt_enabled ~= crt and g.crt_chroma == 0.75)
  assert(not pcall(vim.cmd.NagiToggleCrt, 'on'))
  nagi.toggle_crt()
  assert(g.crt_enabled == crt and g.crt_chroma == 0.75)
  g.crt_chroma = nil
  local function reject(name, value)
    local before = g[name]
    assert(not pcall(function() g[name] = value end))
    assert(vim.deep_equal(g[name], before))
  end
  reject('scroll_easing', 'unknown')
  reject('scroll_easing', { 0, 1, 0 / 0, 1 })
  reject('scroll_duration', -1)
  reject('scroll_duration', math.huge)
  reject('scroll_max_lines', 1.5)
  reject('cursor_smear', 0)
  reject('cursor_duration', 'auto')
  reject('cursor_duration', 0 / 0)
  reject('cursor_duration', math.huge)
  reject('cursor_easing', 'unknown')
  reject('cursor_easing', { 0, 1, 1 })
  reject('cursor_easing', { 0, 1, 2, 1 })
  reject('markdown_auto', 1)
  reject('pdf_scrollbars', 0)
  reject('pdf_cursor', 0)
  assert(g.pdf_cursor == true and g.pdf_scrollbars == true and not nagi.pdf.zoom())
  assert(not pcall(nagi.pdf.zoom, 0) and not pcall(nagi.pdf.zoom, math.huge))
  reject('markdown_heading_scale', { h7 = 1 })
  reject('window_padding', { top = -1 })
  assert(not pcall(function() g.scroll_typo = true end))
  local padding = g.window_padding
  g.window_padding = { left = 8 }
  assert(g.window_padding.left == 8 and g.window_padding.right == padding.right)
  g.window_padding = nil
  assert(vim.deep_equal(g.window_padding, padding))
  assert(vim.fn.exists(':NagiMirror') == 2 and type(nagi.web.mirror) == 'function')
  local persistent = g.web_persistent
  g.web_persistent = not persistent
  assert(g.web_persistent ~= persistent)
  g.web_persistent = nil
  assert(g.web_persistent == persistent)
end)
local replies = {}
vim.api.nvim_create_autocmd('TermResponse', {
  callback = function(ev)
    local seq = ev.data.sequence
    if seq:match('^\27%]11;') or seq == '\27[0n' then
      table.insert(replies, seq)
    end
  end,
})

-- Exercise both entry points without switching the user's macOS Space.
local function check_fullscreen()
  local notify, requests = vim.rpcnotify, 0
  vim.rpcnotify = function(channel, method, ...)
    requests = requests + 1
    assert(channel == 1 and method == 'nagi_toggle_fullscreen' and select('#', ...) == 0)
  end
  local ok, err = pcall(function()
    vim.cmd.NagiToggleFullscreen()
    assert(requests == 1)
    nagi.toggle_fullscreen()
    assert(requests == 2)
    assert(not pcall(vim.cmd.NagiToggleFullscreen, 'on'))
    assert(requests == 2)
  end)
  vim.rpcnotify = notify
  if not ok then io.stderr:write(tostring(err), '\n') end
  return ok
end

-- Each document uses a real renderer slot. A deleted buffer may still exist
-- in the buffer list, so its slot must be released before the next document.
local function check_preview_lifetime()
  local api = vim.api
  local root = vim.fn.tempname()
  vim.fn.mkdir(root, 'p')
  -- Exercise images larger than the old data URL cache cutoff. An edit at
  -- the same path and byte length must still replace the cached bitmap.
  local function image(width)
    vim.fn.writefile({
      ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="16">'):format(width),
      '<!--' .. (' '):rep(128 * 1024) .. '-->',
      '<rect width="100%" height="100%"/></svg>',
    }, root .. '/sample.svg')
  end
  image(16)
  local ns = api.nvim_get_namespaces()['nagi.preview']
  for i = 1, 65 do
    if i == 64 then image(48) end
    local path = root .. '/' .. i .. '.md'
    vim.fn.writefile({ '![sample](sample.svg)' }, path)
    vim.cmd.edit(vim.fn.fnameescape(path))
    local buf = api.nvim_get_current_buf()
    vim.bo[buf].filetype = 'markdown'
    vim.cmd.NagiMarkdown()
    assert(vim.wait(3000, function()
      return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0
    end, 5), 'Missing image in document ' .. i)
    assert(nagi.markdown.get_media_size(0) == (i < 64 and 16 or 48), 'Stale image in document ' .. i)
    vim.cmd.bdelete()
    assert(not api.nvim_buf_is_loaded(buf))
  end
  vim.fn.delete(root, 'rf')
end

local function check_demo_reload()
  local api = vim.api
  local dir = vim.fn.tempname()
  local demo = assert(loadfile('scripts/demo.lua'))
  vim.fn.mkdir(dir, 'p')
  vim.cmd.lcd(vim.fn.fnameescape(dir))
  vim.fn.writefile({ 'NAGI  /  MARKDOWN     [Flowchart](#flowchart)  [Inline SVG](#inline-svg)' }, 'demo.md')
  demo()
  local ns = api.nvim_get_namespaces()
  local function marks(name)
    return api.nvim_buf_get_extmarks(0, ns[name], 0, -1, { details = true })
  end
  assert(#marks('nagi.tag') == 2)
  local header = 'NAGI  /  MARKDOWN     [Inline SVG](#inline-svg)'
  vim.fn.writefile({ '', header, '', '## Inline SVG' }, 'demo.md')
  vim.bo.autoread = true
  vim.cmd.checktime()
  local function check()
    local tags, ranges = marks('nagi.tag'), marks('nagi.demo')
    assert(#tags == 1 and #ranges == 1 and #marks('nagi.svg') == 1)
    assert(tags[1][4].virt_text[1][1] == ' Inline SVG ')
    assert(tags[1][2] == 1 and tags[1][3] == header:find('[', 1, true) - 1)
    assert(ranges[1][2] == 1 and ranges[1][3] == tags[1][3] and ranges[1][4].end_col == #header)
    assert(vim.wo.conceallevel == 2 and not vim.bo.modified)
  end
  check()
  vim.cmd.edit()
  check()
  vim.cmd.bwipeout()
  vim.cmd('lcd -')
  vim.fn.delete(dir, 'rf')
end

local function check_article_updated()
  local api = vim.api
  local path = vim.fn.tempname() .. ' 記事.md'
  local example = assert(loadfile('scripts/markdown-updated.lua'))
  local function label(time)
    local ns = api.nvim_get_namespaces()['nagi.tag']
    local marks = api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
    if not time then return assert(#marks == 0, 'Stale article timestamp') end
    assert(#marks == 1 and marks[1][2] == 0 and marks[1][4].virt_text_pos == 'eol')
    assert(vim.trim(marks[1][4].virt_text[1][1]) == os.date('更新 %Y-%m-%d %H:%M', time))
  end
  vim.cmd.new()
  vim.bo.filetype = 'markdown'
  example()
  example()
  label(nil)
  vim.fn.writefile({ '# 記事' }, path)
  local old = 946684800
  assert(vim.uv.fs_utime(path, old, old))
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  label(old)
  assert(not vim.bo.modified and api.nvim_get_current_line() == '# 記事')
  api.nvim_set_current_line('# 追記')
  label(old)
  vim.cmd('silent write')
  label(vim.fn.getftime(path))
  assert(not vim.bo.modified and vim.deep_equal(vim.fn.readfile(path), { '# 追記' }))
  vim.cmd.edit()
  label(vim.fn.getftime(path))
  vim.bo.filetype = 'text'
  label(nil)
  vim.cmd('bwipeout!')
  api.nvim_del_augroup_by_name('NagiArticleUpdated')
  vim.fn.delete(path)
end

-- Verify that the packaged runtime extends Neovim's own language trees only
-- while the current buffer has a preview. No rendered colors are needed here.
local function check_preview()
  check_preview_lifetime()
  check_demo_reload()
  assert(vim.fn.exists(':NagiCode') == 0, 'unexpected standalone code command')
  local api = vim.api
  local function sample()
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(buf, 0, -1, false, {
      '~~~lua:file.lua',
      'local a = 1',
      '~~~',
      '~~~diff lua',
      '-local b = 2',
      '+local b = 3',
      '~~~',
    })
    vim.bo[buf].filetype = 'markdown'
    vim.treesitter.start(buf, 'markdown')
    return buf
  end
  local function check(buf, enabled)
    vim.treesitter.get_parser(buf):parse(true)
    for _, row in ipairs({ 1, 4, 5 }) do
      local found = false
      for _, capture in ipairs(vim.treesitter.get_captures_at_pos(buf, row, 1)) do
        if capture.lang == 'lua' and capture.capture == 'keyword' then
          found = true
        end
      end
      assert(found == enabled, 'Unexpected injection at row ' .. row)
    end
  end
  -- Exercise independent layouts and lazy decoration in a long document.
  local wide = api.nvim_get_current_win()
  local doc = sample()
  api.nvim_set_current_buf(doc)
  vim.wo[wide][0].conceallevel, vim.wo[wide][0].concealcursor = 1, 'c'
  local lines = {
    '---',
    'title: example',
    '---',
    '',
    '# A title that requires more than twenty cells',
    '',
    '> outer',
    '> > inner',
    '',
    '1. item',
    '',
    '<b>label</b> <img src="badge.svg">',
    '',
    '<div align="center">',
    '  <img src="badge.svg">',
    '</div>',
    '',
    '[^note]: a longer note',
    '',
    '| First column | Second column |',
    '| --- | --- |',
    '| one | two |',
  }
  local table_header = #lines - 3
  for _ = 1, 500 do
    lines[#lines + 1] = ''
  end
  lines[#lines + 1] = '# Tail'
  api.nvim_buf_set_lines(doc, 0, -1, false, lines)
  -- HTML must stay literal, including inline and block images. Catch requests
  -- before loading so a failed download cannot make the test pass.
  local preview = require('nagi.preview')
  local enqueue = preview.enqueue
  local requests = 0
  preview.enqueue = function() requests = requests + 1 end
  local enabled, err = pcall(vim.cmd.NagiMarkdown)
  preview.enqueue = enqueue
  assert(enabled, err)
  assert(requests == 0, 'HTML triggered a preview request')
  local function labels(name)
    local id = api.nvim_get_namespaces()[name]
    local result = {}
    if not id then
      return result
    end
    for _, m in ipairs(api.nvim_buf_get_extmarks(doc, id, 0, -1, { details = true })) do
      local d = m[4]
      if d.hl_group then
        result[d.hl_group] = true
      end
      if d.virt_text then
        result[d.virt_text[1][1]] = true
      end
      if d.virt_lines then
        result[m[2]] = d.virt_lines
      end
    end
    return result
  end
  local initial = labels('nagi.markdown')
  local header = api.nvim_get_hl(0, { name = 'NagiTableHeader', link = false })
  assert(header.bold and header.bg == nil, 'Table headers should be bold without a background')
  assert(initial.NagiMetadata and initial.YAML and not initial.NagiStrong and initial['〔note〕'])
  assert(initial['│'] and initial['@markup.list'] and initial.NagiTableHeader and not initial[table_header])
  assert(initial[4] and not initial[#lines - 1], 'Unexpected viewport coverage')
  vim.cmd('vsplit')
  vim.cmd('vertical resize 20')
  local narrow = api.nvim_get_current_win()
  assert(vim.wait(1000, function()
    return labels('nagi.markdown.' .. wide)[4]
  end, 10))
  local compact = labels('nagi.markdown.' .. narrow)
  assert(compact.NagiMetadata and not compact[4] and compact.NagiTableHeader)
  local wrapped = assert(compact[table_header], 'Missing wrapped header in the narrow split')
  for _, chunks in ipairs(wrapped) do
    local line = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
    local cells = vim.split(line, '│', { plain = true })
    assert(#cells == 4 and cells[1] == '' and cells[4] == '', 'Missing table separators in ' .. line)
    assert(vim.fn.strdisplaywidth(line) <= 20 and line:find('%a'), 'Invalid wrapped header in ' .. line)
  end
  assert(not labels('nagi.markdown.' .. wide)[table_header], 'A narrow split wrapped the wide table')
  vim.cmd('close')
  vim.cmd('normal! Gzt')
  vim.cmd('redraw')
  assert(
    vim.wait(1000, function()
      return labels('nagi.markdown')[#lines - 1]
    end, 10),
    'Missing heading after scroll'
  )
  vim.cmd.vsplit()
  local copy = api.nvim_get_current_win()
  vim.cmd.NagiMarkdown()
  for _, win in ipairs({ wide, copy }) do
    assert(vim.wo[win].conceallevel == 1 and vim.wo[win].concealcursor == 'c',
      'Disabling preview left its conceal options in a split')
  end
  vim.cmd.close()

  -- Only a leading slash selects the workspace, even when a local file is missing.
  local root = vim.fn.tempname()
  vim.fn.mkdir(root .. '/.git', 'p')
  root = assert(vim.uv.fs_realpath(root))
  vim.fn.mkdir(root .. '/note/assets', 'p')
  vim.fn.mkdir(root .. '/assets', 'p')
  for _, path in ipairs({ '/note/assets/a.png', '/assets/a.png', '/assets/b.png' }) do
    vim.fn.writefile({}, root .. path)
  end
  local gallery = sample()
  api.nvim_buf_set_name(gallery, root .. '/note/test.md')
  api.nvim_set_current_buf(gallery)
  api.nvim_buf_set_lines(gallery, 0, -1, false, {
    '| ![a](assets/a.png){width=600} | ![b](/assets/b.png) | 図<br>補足 |',
    '| --- | --- | --- |',
    '| A | B | C |',
    '',
    '![missing|240](assets/b.png)',
    '',
    '![parent](../assets/a.png){width=120}',
    '',
    'See ![wave](assets/a.png){width=16} here.',
    '',
    '![invalid](assets/a.png){width=0}',
    '',
    '[![' .. ('a'):rep(vim.o.columns + 1) .. '](assets/a.png)](demo.md)',
    '',
    'See [![demo](assets/a.png)](demo.md) here.',
    '',
    '[![demo](assets/a.png) caption](demo.md)',
    '',
    '![parent](../assets/a.png){width=120}',
  })
  local items = {}
  preview.enqueue = function(item, ready)
    item.id, item.ready = #items + 1, ready
    items[item.id] = item
  end
  local started, reason = pcall(vim.cmd.NagiMarkdown)
  preview.enqueue = enqueue
  assert(started, reason)
  assert(#items == 10)
  table.sort(items, function(a, b)
    return a.first < b.first or (a.first == b.first and a.col < b.col)
  end)
  assert(items[3].source == root .. '/note/assets/b.png', items[3].source)
  assert(items[4].source == root .. '/assets/a.png', items[4].source)
  assert(items[1].source == root .. '/note/assets/a.png', items[1].source)
  assert(items[2].source == root .. '/assets/b.png', items[2].source)
  assert(items[1].pixels == 600 and items[1].stop == #'| ![a](assets/a.png){width=600}')
  assert(items[3].pixels == 240 and not items[3].inline)
  assert(items[4].pixels == 120 and not items[4].inline)
  assert(items[5].pixels == 16 and items[5].stop == #'See ![wave](assets/a.png){width=16}')
  assert(not items[6].pixels and items[6].stop == #'![invalid](assets/a.png)')
  for i = 7, 9 do
    local item = items[i]
    assert(item.source == root .. '/note/assets/a.png')
    item.width, item.height = 3200, 1386
    item.ready(item)
  end
  assert(items[7].rows > 1, 'A standalone linked image was squeezed into one row')
  assert(items[8].rows == 1 and items[9].rows == 1, 'A linked image covered surrounding text')
  local row = items[7].first
  assert(api.nvim_win_text_height(0, { start_row = row, end_row = row }).all == 1,
    'Wrapped alt text interrupted the image')
  for i = 1, 2 do
    local item = items[i]
    item.width, item.height = 600, 300 * i
    item.ready(item)
  end
  local function slices(row)
    local result = {}
    for _, chunk in ipairs(row) do
      if chunk[2] == 'NagiPreview' then
        result[#result + 1] = chunk[1]
      end
    end
    return result
  end
  local extra
  local ns = api.nvim_get_namespaces()['nagi.markdown']
  for _, mark in ipairs(api.nvim_buf_get_extmarks(gallery, ns, 0, -1, { details = true })) do
    if mark[4].hl_group == 'NagiTableHeader' then
      assert(mark[3] > items[2].stop, 'Image cells inherited the header style')
    end
    extra = mark[4].virt_lines or extra
  end
  assert(extra and #extra > 1 and #slices(extra[1]) == 2 and #slices(extra[#extra]) == 1)
  assert(vim.tbl_contains(extra[1], function(chunk) return chunk[1] == '補足' end, { predicate = true }),
    'Text and adjacent images did not share a continuation')
  local view = items[2].view
  local columns = #slices(extra[1])[2]
  assert(#extra + 1 == math.min(view.height, math.ceil(math.min(600, columns * view.cell_width) / view.cell_height)))
  local function fit(width, height, pixels)
    return view:fit_image({ width = width, height = height, pixels = pixels }, 180, 90)
  end
  local w, h = fit(view.cell_width * 150, view.cell_height * 60)
  assert(w == 150 and h == 60)
  w, h = fit(1, 1)
  assert(w == 1 and h == 1)
  w, h = fit(1600, 800, 250)
  assert(w == math.ceil(250 / view.cell_width) and h == math.ceil(125 / view.cell_height))
  local before = view.width
  local win = api.nvim_get_current_win()
  -- A size override belongs to one occurrence, even with identical links.
  local get, set = nagi.markdown.get_media_size, nagi.markdown.set_media_size
  local font = nagi.get_font_size(win)
  assert(not pcall(get, -1) and not pcall(set, -1, 120))
  for _, item in ipairs({ items[4], items[10] }) do
    item.width, item.height = 320, 160
    item.ready(item)
  end
  api.nvim_win_set_cursor(win, { items[4].first + 1, 0 })
  assert(get(0) == 120 and set(win, 120.5) and get(0) == 120.5)
  api.nvim_win_set_cursor(win, { items[10].first + 1, 0 })
  assert(get(win) == 120)
  api.nvim_win_set_cursor(win, { items[4].first + 1, 0 })
  assert(get(0) == 120.5 and set(0, 1.5) and get(win) == 1.5 and items[4].rows == 1)
  assert(not pcall(set, 0, 0) and not pcall(set, 0, 0 / 0) and not pcall(set, 0, math.huge))
  assert(get(0) == 1.5 and set(0, nil) and get(win) == 120 and items[4].rows > 1)
  assert(nagi.get_font_size(win) == font)
  api.nvim_win_set_cursor(win, { 4, 0 })
  assert(get(0) == nil and set(0, 100) == false)

  local function resized()
    local info = vim.fn.getwininfo(win)[1]
    return view.width == info.width - info.textoff
  end
  nagi.set_font_size(win, nagi.get_font_size(win) * 1.5)
  assert(vim.wait(2000, function() return view.width < before and resized() end, 10),
    'Table retained its pre-zoom dimensions')
  nagi.set_font_size(win, nil)
  assert(vim.wait(2000, function() return view.width == before and resized() end, 10),
    'Table retained its zoomed dimensions')
  vim.cmd.NagiMarkdown()
  vim.fn.delete(root, 'rf')

  local buf, other = sample(), sample()
  api.nvim_set_current_buf(buf)
  check(buf, false)
  vim.cmd.NagiMarkdown()
  check(buf, true)
  check(other, false)
  vim.cmd.NagiMarkdown()
  check(buf, false)

  -- A performance-oriented host may disable all inline injections before
  -- FileType and cache that parser. Only the active preview should opt back in.
  local ts = vim.treesitter
  ts.query.set(
    'markdown',
    'injections',
    [[
    (fenced_code_block (info_string (language) @injection.language)
      (code_fence_content) @injection.content)
  ]]
  )
  local restricted = sample()
  api.nvim_set_current_buf(restricted)
  api.nvim_buf_set_lines(restricted, 0, 0, false, { '**太字** *斜体*', '' })
  local host = ts.get_parser(restricted)
  host:parse(true)
  assert(not host:children().markdown_inline)
  for _ = 1, 2 do
    vim.cmd.NagiMarkdown()
    local preview = ts.highlighter.active[restricted].tree
    assert(preview:children().markdown_inline, 'Preview lost inline Markdown')
    local labels = {}
    local ns = api.nvim_get_namespaces()['nagi.markdown']
    for _, mark in ipairs(api.nvim_buf_get_extmarks(restricted, ns, { 0, 0 }, { 0, -1 }, { details = true })) do
      if mark[4].hl_group then labels[mark[4].hl_group] = true end
    end
    assert(labels.NagiStrong and labels.NagiEmphasis, 'Missing preview typography')
    assert(ts.get_parser(restricted) == host and not host:children().markdown_inline)
    vim.cmd.NagiMarkdown()
    assert(ts.highlighter.active[restricted].tree == host, 'Host parser was not restored')
  end
end

local function check_table_columns(motions, key)
  local api, fn = vim.api, vim.fn
  local width = api.nvim_win_get_width(0)
  local function preview(lines, wrap)
    vim.cmd.NagiMarkdown()
    vim.wo.wrap = wrap
    api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.cmd.NagiMarkdown()
  end
  local function cross(body, wrap)
    local prose = ('x'):rep(wrap and 24 or width * 3)
    local lines = { prose, '', '| ID | 内容 |', '| --- | --- |' }
    vim.list_extend(lines, body)
    vim.list_extend(lines, { '', prose })
    preview(lines, wrap)
    local steps = api.nvim_win_text_height(0, { start_row = 0, end_row = #lines - 1 }).all - 1
    for lhs, direction in pairs(motions) do
      local down = direction == 'down'
      for _, col in ipairs({ 0, 10, 14 }) do
        fn.winrestview({ lnum = down and 1 or #lines, col = col, curswant = col, leftcol = 0, topline = 1 })
        vim.cmd.redraw()
        for _ = 1, steps do key(lhs) end
        local pos = fn.winsaveview()
        assert(pos.lnum == (down and #lines or 1) and pos.col == col and pos.curswant == col and pos.leftcol == 0,
          ('%s across a table shifted prose at column %d (wrap=%s): %s'):format(lhs, col, wrap, vim.inspect(pos)))
      end
    end
  end

  -- The source byte after a hidden URL can be far outside the window.
  local link = '| [link](https://example.com/' .. ('a'):rep(width * 2) .. ') | more |'
  local mixed = { '| X | a<br>b |', link, '| Y | ' .. ('日'):rep(width) .. ' |' }
  cross(mixed, false)
  cross(mixed, true)
  cross({ '| A | B |', '| x | hi |' }, true)

  -- Move between the last screen line above the table and the first one below.
  local text = ('a'):rep(width + 12)
  preview({ '# ' .. text, '| ID | Note |', '| --- | --- |', '| X | ' .. text .. ' |', '- ' .. text }, true)
  local columns = width - fn.getwininfo(api.nvim_get_current_win())[1].textoff
  fn.winrestview({ lnum = 1, col = 6, curswant = 6, topline = 1 })
  vim.cmd.redraw()
  key('gj')
  assert(fn.line('.') == 1 and fn.col('.') == columns + 7, 'Skipped a screen line before a table')
  for _ = 1, 5 do key('gj') end
  assert(fn.line('.') == 5 and fn.col('.') == 7, 'Skipped a screen line after a table')
  for _ = 1, 5 do key('gk') end
  assert(fn.line('.') == 1 and fn.col('.') == columns + 7, 'Lost the last screen line above a table')

  fn.winrestview({ lnum = 5, col = 8, curswant = 8 })
  key('gk')
  key('l')
  local moved = fn.wincol()
  key('gj')
  assert(fn.line('.') == 5 and fn.wincol() == moved, 'Ignored a horizontal move on the last continuation')

  -- With no separating blank line, even a small horizontal scroll can
  -- persist after the cursor has returned to the expected byte.
  vim.wo.wrap = false
  fn.winrestview({ lnum = 1, col = 6, curswant = 6, leftcol = 0, topline = 1 })
  for _ = 1, 5 do key('j') end
  assert(fn.line('.') == 5 and fn.col('.') == 7 and fn.winsaveview().leftcol == 0,
    'The table left the beginning of the next line offscreen')
  vim.wo.wrap = true
end

-- Only the user's expression mappings opt into preview navigation.
local function check_scroll()
  local api, fn = vim.api, vim.fn
  local function key(keys)
    api.nvim_feedkeys(keys, 'mx', false)
    -- feedkeys runs synchronously inside this startup callback.
    api.nvim_exec_autocmds('CursorMoved', { buffer = 0 })
    vim.cmd.redraw()
  end
  local function place(row, top)
    fn.winrestview({ lnum = row, col = 0, curswant = 0, topline = top, topfill = 0 })
    vim.cmd.redraw()
  end
  local old = vim.o.mousescroll
  vim.cmd('botright 12new')
  vim.wo.scrolloff = 0
  local lines = vim.tbl_map(tostring, fn.range(1, 40))
  lines[5] = ('x'):rep(api.nvim_win_get_width(0) + 10)
  lines[21], lines[22], lines[23] = '', '| A | B |', '| --- | --- |'
  lines[24] = '| 1 | ' .. ('日'):rep(api.nvim_win_get_width(0)) .. ' |'
  lines[25] = '| 2 | ' .. table.concat(fn.range(1, 15), '<br>') .. ' |'
  lines[26], lines[27], lines[28] = '| 3 | next |', '| abcd<br>efgh | x |', '# ' .. lines[5]
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.filetype = 'markdown'
  local motions = { j = 'down', k = 'up', gj = 'down', gk = 'up' }
  local function unmapped()
    for lhs in pairs(motions) do
      assert(fn.mapcheck(lhs, 'n') == '', 'Unexpected mapping for ' .. lhs)
    end
  end
  unmapped()
  vim.cmd.NagiMarkdown()
  unmapped()
  local callbacks = {}
  for lhs, direction in pairs(motions) do
    callbacks[lhs] = function()
      return nagi.markdown.scroll_key(direction, #lhs == 2) or lhs
    end
    vim.keymap.set('n', lhs, callbacks[lhs], { buffer = 0, expr = true })
  end
  -- Image slices have no source characters and retain wheel-step scrolling.
  local function image()
    api.nvim_buf_set_extmark(0, api.nvim_get_namespaces()['nagi.preview'], 17, 0, {
      virt_lines = fn['repeat']({ { { 'slice' } } }, 6),
    })
  end
  image()
  vim.o.mousescroll = 'ver:3,hor:6'
  place(18, 8)
  key('j')
  assert(fn.line('.') == 18 and fn.line('w0') == 11, 'Expected one wheel step over the image')
  key('j')
  key('j')
  assert(fn.line('.') == 19, 'Did not resume ordinary movement after the image')
  place(19, 19)
  vim.o.mousescroll = 'ver:2'
  key('k')
  assert(fn.line('.') == 19 and fn.winsaveview().topfill == 2, 'Ignored the updated wheel step')
  key('2k')
  assert(fn.line('.') == 17, 'Counted motion was intercepted')
  place(18, 8)
  vim.o.mousescroll = 'ver:0'
  key('j')
  assert(fn.line('.') == 19, 'A disabled wheel blocked normal movement')
  place(23, 22)
  assert(fn.wincol() == fn.getwininfo(api.nvim_get_current_win())[1].textoff + 1,
    'The table separator pushed the cursor to the right edge')
  place(24, 22)
  local first = fn.winline()
  key('gj')
  assert(fn.line('.') == 24 and fn.winline() == first + 1 and fn.col('.') > 7, 'Skipped a soft wrap')
  local second = fn.col('.')
  key('j')
  assert(fn.line('.') == 24 and fn.winline() == first + 2 and fn.col('.') > second)
  key('gk')
  assert(fn.line('.') == 24 and fn.col('.') == second, 'Did not return to the same source byte')
  place(26, 26)
  api.nvim_win_set_cursor(0, { 26, 6 })
  vim.cmd.redraw()
  local notes = fn.wincol()
  key('k')
  assert(fn.line('.') == 25 and fn.wincol() == notes, 'Entering a continuation changed columns')
  key('j')
  assert(fn.line('.') == 26 and fn.col('.') == 7 and fn.wincol() == notes, 'Leaving a continuation changed columns')
  assert(fn.winsaveview().curswant == fn.virtcol('.') - 1, 'Native j/k inherited a screen column')
  place(25, 23)
  for i = 2, 15 do
    key('j')
    assert(fn.line('.') == 25 and fn.winline() <= 12 and fn.getline('.'):sub(fn.col('.')):match('^%d+') == tostring(i),
      'Missing table continuation ' .. i)
  end
  key('j')
  assert(fn.line('.') == 26 and fn.winline() == 12, 'Could not leave the last continuation')
  key('k')
  assert(fn.line('.') == 25 and fn.winline() == 11, 'Could not re-enter a tall table from below')
  vim.wo.scrolloff = 3
  for _ = 1, 14 do key('k') end
  assert(fn.line('.') == 25 and fn.winline() == 4, 'Crossing the first break jumped past the scrolloff margin')
  vim.wo.scrolloff = 0
  place(27, 26)
  api.nvim_win_set_cursor(0, { 27, 3 })
  vim.cmd.redraw()
  local column = fn.wincol()
  key('j')
  assert(fn.wincol() == column and fn.getline('.'):sub(fn.col('.'), fn.col('.')) == 'f',
    'Hidden markup shifted the desired column')
  key('gk')
  assert(fn.col('.') == 4 and fn.wincol() == column)
  key('j')
  key('l')
  key('k')
  assert(fn.col('.') == 5 and fn.wincol() == column + 1, 'Horizontal movement on a continuation changed columns')
  api.nvim_win_set_cursor(0, { 28, #lines[28] - 1 })
  vim.cmd.redraw()
  assert(not nagi.markdown.scroll_key('up'), 'Default motion skipped ordinary wrapped text')
  assert(nagi.markdown.scroll_key('up', false), 'Buffer motion missed the preceding table')
  key('gk')
  assert(fn.line('.') == 28, 'gk skipped the first screen row after a table')
  assert(vim.deep_equal(api.nvim_buf_get_lines(0, 0, -1, false), lines), 'Movement modified the document')
  vim.o.mousescroll = 'hor:6'
  place(5, 1)
  key('j')
  assert(fn.line('.') == 6, 'Ordinary j stopped on a wrapped line')
  local other = api.nvim_create_namespace('other')
  api.nvim_buf_set_extmark(0, other, 31, 0, { virt_lines = { { { 'annotation' } } } })
  place(32, 21)
  assert(not nagi.markdown.scroll_key('down'), 'Intercepted another plugin’s virtual line')

  check_table_columns(motions, key)
  vim.cmd.NagiMarkdown()
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  for lhs, callback in pairs(callbacks) do
    assert(fn.maparg(lhs, 'n', false, true).callback == callback, 'Preview changed user mapping for ' .. lhs)
    vim.keymap.del('n', lhs, { buffer = 0 })
  end
  unmapped()
  vim.keymap.set('n', 'j', 'gj')
  vim.keymap.set('n', 'k', 'gk')
  vim.cmd.NagiMarkdown()
  assert(fn.mapcheck('gj', 'n') == '' and fn.mapcheck('gk', 'n') == '')
  assert(fn.maparg('j', 'n', false, true).buffer == 0 and fn.maparg('k', 'n', false, true).buffer == 0)
  image()
  place(5, 1)
  key('j')
  assert(fn.line('.') == 5 and fn.col('.') > 1, 'Nagi masked a user mapping')
  place(18, 8)
  assert(nagi.markdown.scroll_key('down') == '3<C-e>')
  vim.cmd.NagiMarkdown()
  assert(not nagi.markdown.scroll_key('down'))
  vim.keymap.del('n', 'j')
  vim.keymap.del('n', 'k')
  vim.o.mousescroll = old
  vim.cmd('bwipeout!')
end

-- A freshly enqueued diagram gets a new token even on a native cache hit.
-- Wait only for new views or edits. Returning to a warm tab must be immediate.
local function check_diagram_tabs()
  local api, md = vim.api, nagi.markdown
  local function token()
    local name = 'nagi.preview'
    if #vim.fn.win_findbuf(api.nvim_get_current_buf()) > 1 then
      name = name .. '.' .. api.nvim_get_current_win()
    end
    local ns = api.nvim_get_namespaces()[name]
    if not ns then return end
    local mark = api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true, limit = 1 })[1]
    return mark and mark[4].virt_text[1][1]:match('^(%d+):')
  end
  local function loaded(old)
    local id
    assert(vim.wait(5000, function()
      id = token()
      return id and id ~= old
    end, 10), 'Missing or stale Mermaid diagram')
    return id
  end

  local original, width = assert(token()), md.get_media_size(0)
  vim.cmd.tabnew()
  api.nvim_buf_set_lines(0, 0, -1, false, { '~~~mermaid', 'flowchart LR', 'A --> B', '~~~' })
  vim.bo.filetype = 'markdown'
  vim.cmd.NagiMarkdown()
  local other = loaded()
  vim.cmd.tabprevious()
  assert(token() == original, 'Recreated diagram after a tab switch')
  vim.cmd.tabnext()
  assert(token() == other, 'Lost the other tab’s diagram')
  vim.cmd('bwipeout!')

  vim.cmd('tab split')
  local copy = loaded()
  assert(md.zoom(0.8))
  local zoomed = md.get_media_size(0)
  vim.cmd.tabprevious()
  local first = loaded()
  assert(first == original and first ~= copy, 'Changing namespace replaced the original preview')
  assert(md.get_media_size(0) == width, 'Tab zoom leaked into the original window')
  vim.cmd.tabnext()
  assert(token() == copy and md.get_media_size(0) == zoomed, 'Lost zoom in the second tab')
  vim.cmd.tabprevious()
  assert(token() == first, 'Recreated the original window’s diagram')
  api.nvim_buf_set_lines(0, 3, 4, false, { 'A0[Edited] --> A1[Node 1]' })
  api.nvim_exec_autocmds('TextChanged', { buffer = 0 })
  local edited = loaded(first)
  vim.cmd.tabnext()
  loaded(copy)
  vim.cmd.tabclose()

  -- Fill the shared renderer while the diagram is hidden. Its slot should
  -- be reclaimable, then the diagram should resume as soon as one is free.
  vim.cmd.tabnew()
  local svg = { source = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"/>', width = 1 }
  local release = {}
  for i = 1, 64 do release[i] = nagi.svg(0, 0, 0, svg) end
  local ns = api.nvim_get_namespaces()['nagi.svg']
  assert(vim.wait(5000, function()
    return #api.nvim_buf_get_extmarks(0, ns, 0, -1, { type = 'virt_text' }) == 64
  end, 10), 'A hidden tab exhausted the renderer slots')
  vim.cmd.tabprevious()
  assert(not token(), 'Expected eviction under pressure')
  release[1]()
  loaded(edited)
  vim.cmd.tabnext()
  vim.cmd('bwipeout!')
end

-- Use the packaged renderer and the fractional label size in the test CSS.
local function check_diagram_size()
  local api, md = vim.api, nagi.markdown
  vim.cmd('botright 16new')
  local lines = { 'intro', '~~~mermaid', 'flowchart TD' }
  for i = 0, 18 do
    lines[#lines + 1] = ('A%d[Node %d] -->|x| A%d[Node %d]'):format(i, i, i + 1, i + 1)
  end
  vim.list_extend(lines, { '~~~', 'tail' })
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.filetype = 'markdown'
  api.nvim_win_set_cursor(0, { 2, 0 })
  local preview = require('nagi.preview')
  local enqueue, diagram = preview.enqueue
  preview.enqueue = function(item, ready)
    diagram = item
    enqueue(item, ready)
  end
  local ok, err = pcall(vim.cmd.NagiMarkdown)
  preview.enqueue = enqueue
  assert(ok, err)
  assert(vim.wait(5000, function() return md.get_media_size(0) end, 10), 'Missing Mermaid diagram')
  assert(diagram.label_size == 12.5, 'Expected the styled node label size')
  local function matches(font)
    local width = md.get_media_size(0)
    return width and math.abs(width * diagram.label_size / diagram.width - font) < 1e-6
  end
  local base = nagi.get_font_size(0)
  assert(matches(base) and diagram.rows > 24, 'Tall diagram did not match the window font')

  -- A single block of virtual lines taller than the window skips slices
  -- when the cursor moves between its adjacent buffer lines.
  local marks = api.nvim_buf_get_extmarks(0, diagram.view.media, 0, -1, { details = true })
  local next_row = 0
  for _, mark in ipairs(marks) do
    local details = mark[4]
    local count = 1 + #(details.virt_lines or {})
    assert(count <= api.nvim_win_get_height(0), 'Too many virtual rows on one source line')
    assert(tonumber(details.virt_text[1][1]:match('^%d+:(%d+):')) == next_row, 'Missing diagram slice')
    next_row = next_row + count
  end
  assert(next_row == diagram.rows)
  -- The last slice is above the tail. The API works without owning any keys.
  assert(vim.fn.mapcheck('j', 'n') == '' and vim.fn.mapcheck('k', 'n') == '')
  local pos = vim.fn.winsaveview()
  vim.fn.winrestview({ lnum = #lines, topline = #lines, topfill = 0 })
  vim.cmd.redraw()
  assert(md.scroll_key('up') == '3<C-y>', 'Could not scroll back into the Mermaid diagram')
  vim.fn.winrestview(pos)
  -- Publish the new split to the GUI before requesting its grid resize.
  vim.cmd.redraw()
  local columns = diagram.view.width
  nagi.set_font_size(0, base * 1.25)
  assert(vim.wait(2000, function()
    return diagram.view.width < columns and matches(base * 1.25)
  end, 10), 'Diagram ignored window zoom')
  assert(md.zoom(0.8) and matches(base), 'Manual zoom was ignored')
  vim.cmd('NagiMarkdownZoom reset')
  assert(matches(base * 1.25), 'Reset did not restore automatic sizing')
  nagi.set_font_size(0, nil)
  assert(vim.wait(2000, function()
    return diagram.view.width == columns and matches(base)
  end, 10), 'Diagram did not return to the original font size')
  check_diagram_tabs()
  vim.cmd('bwipeout!')
end

-- Reopening a preview may find both cached diagrams and new work. Check the
-- real renderer and the positions at the end of each batched reply.
local function check_preview_cache()
  local api = vim.api
  vim.cmd.tabnew()
  local lines = {}
  for i = 1, 3 do
    vim.list_extend(lines, { '~~~mermaid', 'flowchart LR', 'A[Cache ' .. i .. '] --> B', '~~~', '' })
  end
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.filetype = 'markdown'
  local ns = api.nvim_get_namespaces()['nagi.preview']
  local function rows()
    return #api.nvim_buf_get_extmarks(0, ns, 0, -1, { type = 'virt_text' })
  end
  local function open()
    vim.cmd.NagiMarkdown()
    assert(vim.wait(5000, function() return rows() == 12 end, 5), 'Incomplete diagram batch')
  end
  local function close()
    vim.cmd.NagiMarkdown()
    assert(rows() == 0)
  end
  open()
  close()
  local cached = nagi._preview_cached
  local replies = {}
  nagi._preview_cached = function(hits)
    cached(hits)
    replies[#replies + 1] = { #hits, rows() }
  end
  local ok, err = pcall(function()
    open()
    close()
    api.nvim_buf_set_lines(0, 7, 8, false, { 'A[Changed] --> C' })
    open()
    -- Cancel an in-flight cache lookup before Neovim can receive its reply.
    -- The stale batch must not draw anything or stall the following request.
    close()
    vim.cmd.NagiMarkdown()
    close()
    open()
  end)
  nagi._preview_cached = cached
  assert(ok, err)
  assert(vim.deep_equal(replies, { { 3, 12 }, { 2, 8 }, { 3, 0 }, { 3, 12 } }), vim.inspect(replies))

  -- A single cached diagram must not queue behind another tab's renderer.
  close()
  api.nvim_buf_set_lines(0, 4, -1, false, {})
  vim.cmd.tabnew()
  api.nvim_buf_set_lines(0, 0, -1, false, { '~~~mermaid', 'flowchart LR', 'X --> Y', '~~~' })
  vim.bo.filetype = 'markdown'
  local ready, held = nagi._preview_ready
  nagi._preview_ready = function(...) held = { ... } end
  vim.cmd.NagiMarkdown()
  vim.cmd.tabprevious()
  vim.cmd.NagiMarkdown()
  local restored = vim.wait(5000, function() return held and rows() == 4 end, 5)
  nagi._preview_ready = ready
  assert(restored, 'Cache hit blocked by a hidden tab')
  ready(unpack(held))
  vim.cmd.tabnext()
  assert(rows() == 4)
  vim.cmd('bwipeout!')
  vim.cmd('bwipeout!')
end

-- Keep the host's highlighter, annotations, cursor and filetype. A plugin
-- can replace several replies at once, including while focus is elsewhere.
local function check_chat()
  local api, ts = vim.api, vim.treesitter
  local buf = api.nvim_create_buf(false, true)
  api.nvim_set_current_buf(buf)
  vim.bo.filetype = 'agentchat'
  vim.wo.conceallevel, vim.wo.concealcursor = 1, 'c'
  local lines = {
    '# User', '~~~md', '# Question', '~~~',
    '# Agent', '# Result', '**ready**', '| Name | Value |', '| --- | --- |', '| A | B |',
    '~~~lua', '# In a sample', '~~~',
    '# Tool', '~~~md', '# Log', '~~~',
    '```Markdown', '## Another reply', '**strong**', '```', '# Input',
  }
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_win_set_cursor(0, { 6, 0 })
  local actions = api.nvim_create_namespace('chat.actions')
  api.nvim_buf_set_extmark(buf, actions, 4, 0, { virt_text = { { 'retry', 'Title' } } })
  ts.start(buf, 'lua')
  local host = ts.highlighter.active[buf]
  local ns = api.nvim_get_namespaces()
  local function marks(name)
    return api.nvim_buf_get_extmarks(buf, ns[name or 'nagi.markdown'], 0, -1, { details = true })
  end
  local function has(row, group)
    for _, m in ipairs(marks()) do
      if m[2] == row and (m[4].hl_group == group or (group == 'heading' and m[4].virt_lines)) then return true end
    end
    return false
  end
  local function reply(first, stop, kind)
    return { start_row = first, end_row = stop, filetype = kind }
  end
  vim.bo.modifiable = false
  nagi.render(buf, { reply(5, 13, 'markdown'), reply(17, 21, 'fences') })
  assert(has(5, 'heading') and has(6, 'NagiStrong') and has(7, 'NagiTableHeader'))
  assert(has(18, 'heading') and has(19, 'NagiStrong'))
  for _, mark in ipairs(marks()) do
    local r = mark[2]
    assert(r >= 5 and r < 10 or r >= 17 and r < 21, 'Decorated host text or a Lua example')
  end
  assert(api.nvim_win_get_cursor(0)[2] == 0 and vim.bo.filetype == 'agentchat')
  assert(ts.highlighter.active[buf] == host and ts.get_parser(buf, 'lua') == host.tree)
  assert(vim.deep_equal(lines, api.nvim_buf_get_lines(buf, 0, -1, false)) and not vim.bo.modifiable)
  assert(not pcall(nagi.render, buf, { reply(5, 10, 'md'), reply(9, 12, 'fences') }))
  assert(not pcall(nagi.render, buf, reply(0, #lines + 1, 'md')))
  assert(not pcall(nagi.render, buf, reply(1, 3, 'unknown')))
  assert(has(5, 'heading') and has(18, 'heading'), 'Invalid replacement cleared the previous replies')

  -- Simulate a plugin inserting history above the response, then replacing it.
  vim.bo.modifiable = true
  api.nvim_buf_set_lines(buf, 0, 0, false, { 'History' })
  assert(vim.wait(1000, function() return has(6, 'heading') and has(19, 'heading') end, 5))
  api.nvim_buf_set_lines(buf, 6, 14, false, { '# Replacement' })
  assert(vim.wait(1000, function() return not has(6, 'heading') and has(12, 'heading') end, 5))
  vim.cmd('7NagiInline markdown')
  assert(has(6, 'heading') and not has(12, 'heading'))
  vim.cmd.NagiInline()
  assert(#marks() == 0 and #marks('nagi.inline.ranges') == 0 and #marks('chat.actions') == 1)
  assert(vim.wo.conceallevel == 1 and vim.wo.concealcursor == 'c' and ts.highlighter.active[buf] == host)

  api.nvim_buf_set_lines(buf, 0, -1, false, { '~~~md', '# Pending' })
  nagi.render(buf)
  assert(#marks() == 0)
  vim.cmd('botright new')
  api.nvim_buf_set_lines(buf, -1, -1, false, { '~~~', '~~~md', '# Next', '~~~' })
  assert(vim.wait(1000, function() return has(1, 'heading') and has(4, 'heading') end, 5),
    'No preview after a background update')
  api.nvim_buf_set_lines(buf, 0, -1, false, { '# Input' })
  assert(vim.wait(1000, function() return #marks() == 0 end, 5))
  vim.cmd('bwipeout!')
  nagi.render(buf, {})
  assert(api.nvim_get_current_buf() == buf)
  api.nvim_buf_delete(buf, { force = true })

  -- Full Markdown documents use the same detector and preserve code samples.
  buf = api.nvim_create_buf(false, true)
  api.nvim_set_current_buf(buf)
  vim.bo.filetype = 'markdown'
  api.nvim_buf_set_lines(buf, 0, -1, false, {
    '  ~~~md', '  ## Indented', '  ~~~', '~~~lua', '# Example', '~~~', '~~~md', '# Unfinished',
  })
  vim.cmd.NagiMarkdown()
  vim.cmd.redraw()
  assert(has(1, 'heading') and not has(4, 'heading') and not has(7, 'heading'))
  vim.cmd.NagiMarkdown()
  api.nvim_buf_delete(buf, { force = true })
end

local function check_chat_media()
  local api = vim.api
  vim.cmd.tabnew()
  local buf = api.nvim_get_current_buf()
  vim.bo.buftype, vim.bo.filetype = 'nofile', 'agentchat'
  vim.cmd('setlocal wrap linebreak breakindent showbreak=↳ conceallevel=1 concealcursor=c')
  local width = api.nvim_win_get_width(0)
  local long = ('応答 text '):rep(width)
  local function rows(row)
    local height = api.nvim_win_text_height(0, { start_row = row, end_row = row })
    return height.all - height.fill
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, {
    '~~~html', '<script>throw Error()</script><img src="https://example.invalid/test">', '~~~',
    '~~~~markdown', '![private](assets/nagi.svg)',
    '```mermaid', 'flowchart LR', 'A --> B' .. (' '):rep(width * 2), '```', '~~~~',
    '~~~svg', '<svg xmlns="http://www.w3.org/2000/svg" width="50" height="30"><title>' .. long
      .. '</title><rect width="50" height="30"/></svg>', '~~~',
    '~~~math', 'x^2' .. (' '):rep(width * 2), '~~~', 'Input',
  })
  local function kind(row)
    api.nvim_win_set_cursor(0, { row + 1, 0 })
    return nagi.markdown.media_at_cursor()
  end
  vim.cmd.NagiInline()
  api.nvim_buf_set_lines(buf, -2, -1, false, { 'Edited while rendering' })
  assert(vim.wait(5000, function()
    return kind(14) == 'math' and kind(6) == 'mermaid' and kind(11) == 'svg'
  end, 10), vim.inspect({ kind(14), kind(6), kind(11) }))
  for _, row in ipairs({ 7, 11, 14 }) do
    assert(rows(row) == 1, 'Wrapped source interrupted ' .. kind(row))
  end
  assert(kind(1) == nil and kind(4) == nil, 'Previewed active content or a local file')
  nagi.render(0, { start_row = 6, end_row = 8, filetype = 'mermaid' })
  assert(kind(6) == 'mermaid' and kind(5) == nil and kind(8) == nil and kind(11) == nil)
  api.nvim_buf_set_lines(buf, 0, -1, false, { '~~~html', '<b>Former reply</b>', '~~~' })
  nagi.render(0)
  api.nvim_buf_set_lines(buf, 0, -1, false, { '~~~html', '<b>New reply</b>', '~~~', 'Input' })
  assert(vim.wait(5000, function() return kind(1) == 'html' end, 10), 'HTML missing after regeneration')
  local html = '<div title="' .. long .. '">Reply</div>'
  api.nvim_buf_set_lines(buf, 0, -1, false, { '', html, long, html })
  nagi.render(0, { start_row = 0, end_row = 2, filetype = 'html' })
  assert(vim.wait(5000, function() return kind(0) == 'html' end, 10), 'Missing HTML range')
  assert(nagi.markdown.zoom(0.75), 'Unable to resize a preview beginning on an empty row')

  -- A chat plugin can also supply its own snapshot of a standalone HTML line.
  local preview = require('nagi.preview')
  local ns = api.nvim_create_namespace('chat.snapshot')
  local view = { buf = buf, width = width, media = ns, tab = api.nvim_get_current_tabpage() }
  local item = {
    view = view, kind = 'html', source = html, pixels = 320, dark = false, bg = 0,
    first = 3, last = 3, columns = width,
  }
  view.blocks = { item }
  preview.enqueue(item, function() require('nagi.markdown.media').display(view) end)
  preview.pump()
  assert(vim.wait(5000, function() return item.width end, 10), 'Missing chat snapshot')
  assert(rows(1) == 1 and rows(3) == 1 and rows(2) > 1, 'Only prose should wrap between previews')
  vim.wo.wrap = false
  assert(rows(1) == 1 and rows(2) == 1 and rows(3) == 1)
  vim.wo.wrap = true
  assert(kind(1) == 'html' and rows(1) == 1 and rows(2) > 1 and rows(3) == 1)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  preview.release(item)

  -- A host can reset both options after attaching its highlighter.
  vim.cmd('setlocal conceallevel=0 concealcursor=')
  assert(vim.wait(1000, function() return rows(1) == 1 end, 10), 'Host options exposed the HTML source')
  nagi.render(0, {})
  assert(vim.wo.conceallevel == 0 and vim.wo.concealcursor == '' and vim.wo.wrap)
  assert(rows(1) > 1 and rows(3) > 1 and api.nvim_buf_get_lines(buf, 1, 2, false)[1] == html)
  assert(not kind(1) and #api.nvim_buf_get_extmarks(buf, api.nvim_get_namespaces()['nagi.preview'], 0, -1, {}) == 0)
  vim.cmd('bwipeout!')
end

local function check_media_window()
  local api = vim.api
  vim.cmd('botright 9new | setlocal wrap linebreak nonumber norelativenumber signcolumn=no')
  vim.bo.buftype, vim.bo.filetype = 'nofile', 'markdown'
  -- The source fits until the host enables line numbers, without resizing the split.
  local width = api.nvim_win_get_width(0)
  api.nvim_buf_set_lines(0, 0, -1, false, { '~~~math', 'x^2' .. (' '):rep(width - 4), '~~~' })
  vim.cmd.NagiMarkdown()
  assert(vim.wait(5000, function() return nagi.markdown.media_at_cursor() == 'math' end, 10))
  vim.wo.number = true
  assert(vim.wait(1000, function()
    local h = api.nvim_win_text_height(0, { start_row = 1, end_row = 1 })
    return h.all - h.fill == 1
  end, 10), 'Wrapped formula after enabling line numbers')
  vim.cmd.NagiMarkdown()

  -- At the end of a reply there is no following line to scroll into.
  vim.bo.filetype = 'agentchat'
  for _, body in ipairs({ { 'A' }, { 'A', 'B', 'C', 'D' } }) do
    body[1] = '<div style="height:940px">' .. body[1]
    body[#body] = body[#body] .. '</div>'
    local lines = vim.list_extend({ '~~~html' }, body)
    lines[#lines + 1] = '~~~'
    api.nvim_buf_set_lines(0, 0, -1, false, lines)
    nagi.render(0, { start_row = 0, end_row = #lines, filetype = 'markdown' })
    api.nvim_win_set_cursor(0, { 2, 0 })
    assert(vim.wait(5000, function() return nagi.markdown.media_at_cursor() == 'html' end, 10))
    local ns = api.nvim_get_namespaces()['nagi.preview']
    local rows = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
      if mark[4].virt_text then
        local count = 1 + #(mark[4].virt_lines or {})
        assert(count <= api.nvim_win_get_height(0), 'Unreachable HTML slices in a short split')
        rows = rows + count
      end
    end
    assert(rows > 0 and (#body == 1 or rows > api.nvim_win_get_height(0)), 'Tall HTML was squeezed into one screen')
    nagi.render(0, {})
  end
  vim.cmd('bwipeout!')
end

local function verify()
  local win = vim.api.nvim_get_current_win()
  local base = nagi.get_font_size(win)
  assert(not pcall(nagi.set_font_size, -1, 18))
  assert(not pcall(nagi.set_font_size, 0, 0))
  assert(not pcall(nagi.set_font_size, 0, 129))
  assert(not pcall(nagi.set_font_size, 0, 0 / 0))
  assert(nagi.get_font_size(0) == base)
  vim.api.nvim_ui_send('\27]11;?\7\27[5n\27]11;?\27\\')
  local ready = vim.wait(1000, function()
    return #replies >= 3
  end, 5)
  local messages = vim.fn.execute('messages')
  local ok = identified
    and check_fullscreen()
    and not messages:find('E1568')
    and ready
    and replies[1]:match('^\27%]11;rgb:%x%x/%x%x/%x%x$')
    and replies[2] == '\27[0n'
    and replies[3] == replies[1]
  if vim.env.NAGI_CASE then
    ok = ok
      and vim.env.NAGI_WRAPPED == '1'
      and vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)) == vim.uv.fs_realpath(vim.env.NAGI_CASE)
      and vim.api.nvim_get_current_line() == 'test'
  end
  if not ok then
    io.stderr:write(
      vim.inspect({
        nagi = identified,
        messages = messages,
        replies = replies,
        wrapped = vim.env.NAGI_WRAPPED,
        expected = vim.env.NAGI_CASE,
        actual = vim.api.nvim_buf_get_name(0),
        line = vim.api.nvim_get_current_line(),
      }),
      '\n'
    )
  end
  local passed, err = pcall(function()
    assert(options_ready, options_error)
    if vim.env.NAGI_CASE then
      check_scroll()
      check_diagram_size()
      check_preview_cache()
      check_chat_media()
      check_media_window()
    end
    check_chat()
    check_preview()
    check_article_updated()
  end)
  if not passed then
    io.stderr:write(tostring(err), '\n')
  end
  vim.cmd(ok and passed and 'qa!' or 'cquit 1')
end

-- Wait until Neovim has opened the argument file, even on a cold start.
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    vim.defer_fn(verify, 100)
  end,
})
