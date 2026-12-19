local api = vim.api
local sizes = {}

local function window(win)
  if win == 0 then return api.nvim_get_current_win() end
  assert(type(win) == 'number' and win % 1 == 0 and api.nvim_win_is_valid(win),
    'expected a valid window ID or 0')
  return win
end

function nagi._window_scale(win, base)
  return (sizes[win] or base) / base
end

function nagi.get_font_size(win)
  return sizes[window(win)] or tonumber(vim.o.guifont:match('^[^,]-:h([%d.]+)')) or 16
end

function nagi.set_font_size(win, size)
  win = window(win)
  assert(size == nil or (type(size) == 'number' and size >= 1 and size <= 128),
    'font size must be between 1 and 128 points or nil')
  if sizes[win] == size then return end
  vim.rpcnotify(1, 'nagi_set_font_size', win, size or vim.NIL)
  sizes[win] = size
  nagi._refresh_metrics(win)
end

api.nvim_create_autocmd('WinClosed', { callback = function(ev)
  local win = tonumber(ev.match)
  if sizes[win] then
    sizes[win] = nil
    vim.rpcnotify(1, 'nagi_window_closed', win)
  end
end })
