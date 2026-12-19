local api = vim.api
local web = {}
local pages = {}
local pending = false

-- A WKWebView has a single parent. Prefer the focused split when a buffer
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
      vim.rpcnotify(1, 'nagi_web_window', buf, target, bar)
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

function nagi._web_activate(buf)
  local page = pages[buf]
  if page and page.win ~= 0 and api.nvim_win_is_valid(page.win)
      and api.nvim_win_get_buf(page.win) == buf and api.nvim_win_get_tabpage(page.win) == api.nvim_get_current_tabpage() then
    api.nvim_set_current_win(page.win)
  end
end

local function close(buf)
  if not pages[buf] then return end
  pages[buf] = nil
  vim.rpcnotify(1, 'nagi_web_close', buf)
end

---Open an HTTP(S) URL or a local file in a new split. Delete the buffer to close it.
---@param source string
---@return integer bufnr
function web.open(source)
  assert(type(source) == 'string' and source ~= '', 'expected a URL or file path')
  local url = source
  local host = source:lower():match('^https?://([^/?#]+)')
  if not host then
    local path = vim.fn.fnamemodify(source, ':p')
    assert(vim.fn.filereadable(path) == 1, 'expected an HTTP(S) URL or readable file')
    url = vim.uri_from_fname(path)
  end
  local buf = api.nvim_create_buf(false, true)
  local ok, err = pcall(function()
    assert(vim.rpcrequest(1, 'nagi_web_open', buf, url), 'invalid web address')
    pages[buf] = {}
    local label = host and host:gsub('^.*@', '') or vim.fn.fnamemodify(source, ':t')
    api.nvim_buf_set_name(buf, 'nagi-web://' .. buf .. '/' .. label)
    api.nvim_create_autocmd({ 'BufDelete', 'BufWipeout' }, {
      buffer = buf, once = true, callback = function() close(buf) end,
    })
    api.nvim_buf_set_lines(buf, 0, -1, false, { label })
    vim.bo[buf].bufhidden = 'hide'
    vim.bo[buf].buflisted = true
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = 'nagiweb'
    local win = api.nvim_open_win(buf, true, { split = 'right' })
    assert(pages[buf] and api.nvim_win_get_buf(win) == buf, 'web buffer closed while opening')
    sync()
  end)
  if not ok then
    close(buf)
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    error(err, 0)
  end
  return buf
end

---Reload a web buffer without changing the current window.
---@param buf? integer Buffer number returned by open(). Omit or pass 0 for the current buffer.
function web.reload(buf)
  if buf == nil or buf == 0 then buf = api.nvim_get_current_buf() end
  assert(pages[buf], 'expected a live web buffer')
  vim.rpcnotify(1, 'nagi_web_reload', buf)
end

api.nvim_create_user_command('NagiWeb', function(opts)
  web.open(opts.fargs[1])
end, { nargs = 1, complete = 'file', desc = 'Open a URL or file in a WebKit split' })

return web
