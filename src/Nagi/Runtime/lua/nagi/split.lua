local api = vim.api
local split = {}
-- :edit! and :bdelete can reuse a buffer number. Async callbacks must
-- identify the specific load, not just its filename or Neovim buffer.
local pages, loads = {}, {}
local serial = 0
local pending = false

-- A native view has a single parent. Prefer the focused split when a buffer
-- appears twice, and keep its page alive while it is hidden.
local function sync()
  pending = false
  local current = api.nvim_get_current_win()
  local windows = api.nvim_tabpage_list_wins(0)
  for buf, page in pairs(pages) do
    local target = 0
    for _, win in ipairs(windows) do
      if api.nvim_win_get_buf(win) == buf and api.nvim_win_get_config(win).relative == '' then
        if target == 0 or win == page.win then target = win end
        if win == current then target = win break end
      end
    end
    local bar = target ~= 0 and vim.fn.getwininfo(target)[1].winbar or 0
    if target ~= page.win or bar ~= page.bar then
      page.win, page.bar = target, bar
      vim.rpcnotify(1, 'nagi_view_window', page.token, target, bar)
      if page.attach and target ~= 0 then page.attach(target, buf) end
    end
  end
end

local function refresh()
  if pending or not next(pages) then return end
  pending = true
  vim.schedule(sync)
end

api.nvim_create_autocmd({ 'BufWinEnter', 'BufWinLeave', 'WinEnter', 'WinClosed', 'TabEnter', 'WinResized' },
  { callback = refresh })
api.nvim_create_autocmd('OptionSet', { pattern = 'winbar', callback = refresh })

function split.activate(token)
  local page = loads[token]
  local win = page and page.win
  if win and win ~= 0 and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == page.buf
      and api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage() then
    api.nvim_set_current_win(win)
    return win, page
  end
end
nagi._view_activate = split.activate

local function close(page)
  if not loads[page.token] then return end
  pages[page.buf], loads[page.token] = nil, nil
  if not page.failed then vim.rpcnotify(1, 'nagi_view_close', page.token) end
  api.nvim_del_autocmd(page.cleanup)
  if page.close then page.close() end
end

function split.get(buf, kind)
  local page = pages[buf]
  if page and page.kind == kind then return page end
end

function nagi._media_ready(token, ok, text)
  local page = loads[token]
  if not page or page.ready or page.failed then return end
  local buf = page.buf
  if not ok then
    local message = 'Nagi ' .. page.kind:upper() .. ': ' .. text
    if not page.file then
      api.nvim_buf_delete(buf, { force = true })
      vim.notify(message, vim.log.levels.WARN)
      return
    end
    -- An :edit failure must not close a window the user already had.
    page.failed = true
    vim.rpcnotify(1, 'nagi_view_close', token)
    text = message
  end
  local lines = vim.split(text, '\n', { plain = true })
  vim.bo[buf].readonly = false
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  page.ready = ok
  local win = page.win
  if page.attach and win and win ~= 0 and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
    page.attach(win, buf)
  end
end

-- Attach to the buffer selected by Neovim, whether read from a real file
-- or created for an explicit :NagiWeb / :NagiPdf split.
function split.attach(buf, kind, source, file)
  assert(not pages[buf], 'buffer already has a native view')
  serial = serial + 1
  local page = { buf = buf, kind = kind, token = serial, file = file }
  assert(vim.rpcrequest(1, 'nagi_' .. kind .. '_open', page.token, source), 'invalid ' .. kind .. ' source')
  pages[buf], loads[page.token] = page, page
  -- Removing a file from the buffer list (e.g. :set nobuflisted) also
  -- fires BufDelete. Keep the original protected until its text is freed.
  local events = file and 'BufUnload' or { 'BufUnload', 'BufDelete', 'BufWipeout' }
  page.cleanup = api.nvim_create_autocmd(events, {
    buffer = buf, callback = function() close(page) end,
  })
  refresh()
  return page
end

function split.open(kind, source, label)
  local buf = api.nvim_create_buf(false, true)
  local ok, err = pcall(function()
    api.nvim_buf_set_name(buf, 'nagi-' .. kind .. '://' .. buf .. '/' .. label)
    local page = split.attach(buf, kind, source, false)
    api.nvim_buf_set_lines(buf, 0, -1, false, { label })
    vim.bo[buf].bufhidden = kind == 'mirror' and 'wipe' or 'hide'
    vim.bo[buf].buflisted = true
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = 'nagi' .. kind
    local win = api.nvim_open_win(buf, true, { split = 'right' })
    assert(pages[buf] == page and api.nvim_win_get_buf(win) == buf, kind .. ' buffer closed while opening')
    sync()
  end)
  if not ok then
    if pages[buf] then close(pages[buf]) end
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    error(err, 0)
  end
  return buf
end

return split
