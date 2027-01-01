local api = vim.api
local split = require('nagi.split')
local web = {}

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
  local label = host and host:gsub('^.*@', '') or vim.fn.fnamemodify(source, ':t')
  return split.open('web', url, label)
end

---Open or focus the window mirror. Select the source with the macOS picker.
---@return integer bufnr
function web.mirror(...)
  assert(select('#', ...) == 0, 'choose a window in the macOS picker')
  for _, win in ipairs(api.nvim_list_wins()) do
    local buf = api.nvim_win_get_buf(win)
    if split.get(buf, 'mirror') and api.nvim_win_get_config(win).relative == '' then
      api.nvim_set_current_win(win)
      return buf
    end
  end
  return split.open('mirror', '', 'Window')
end

---Reload a web buffer without changing the current window.
---@param buf? integer Buffer number returned by open(). Omit or pass 0 for the current buffer.
function web.reload(buf)
  if buf == nil or buf == 0 then buf = api.nvim_get_current_buf() end
  local page = assert(split.get(buf, 'web'), 'expected a live web buffer')
  vim.rpcnotify(1, 'nagi_web_reload', page.token)
end

api.nvim_create_user_command('NagiWeb', function(opts)
  web.open(opts.fargs[1])
end, { nargs = 1, complete = 'file', desc = 'Open a URL or file in a WebKit split' })

api.nvim_create_user_command('NagiMirror', function() web.mirror() end,
  { desc = 'Mirror a window selected with the macOS picker' })

return web
