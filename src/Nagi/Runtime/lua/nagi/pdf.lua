local api = vim.api
local split = require('nagi.split')
local pdf = {}
local ns = api.nvim_create_namespace('nagi.pdf')
local watching = 0
-- Map Visual and Select modes to Neovim's region types.
local region = { v = 'v', s = 'v', V = 'V', S = 'V', ['\22'] = '\22', ['\19'] = '\22' }

-- Neovim uses byte columns. PDFKit indexes NSString in UTF-16 code units.
local function column(buf, row, byte)
  if byte <= 0 then return 0 end
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
  return vim.str_utfindex(line, 'utf-16', byte, false)
end

local function search(mode)
  if mode == 'c' and vim.o.incsearch then
    local cmd = vim.fn.getcmdtype()
    if cmd == '/' or cmd == '?' then return vim.fn.getcmdline() end
  end
  if mode and vim.v.hlsearch == 1 then return vim.fn.getreg('/') end
end

local function sync(win, buf)
  local page = split.get(buf, 'pdf')
  if not page or not page.ready or win ~= page.win then return end
  local cursor = api.nvim_win_get_cursor(win)
  local row = cursor[1] - 1
  local mode = win == api.nvim_get_current_win() and api.nvim_get_mode().mode
  local kind = region[mode]
  local first, start, last, finish = -1, 0, -1, 0
  if kind then
    local anchor = vim.fn.getpos('v')
    if kind == 'V' then
      first, last = math.min(anchor[2], row + 1) - 1, math.max(anchor[2], row + 1) - 1
      finish = 2147483647
    elseif kind == 'v' or anchor[2] == row + 1 then
      -- Only single-line blocks fit the continuous span sent to the PDF view.
      -- getregionpos accounts for reversed selections and 'selection'=exclusive.
      local segment = vim.fn.getregionpos(anchor, vim.fn.getpos('.'), { type = kind })
      if #segment > 0 then
        local a, b = segment[1][1], segment[#segment][2]
        first, start, last, finish = a[2] - 1, a[3] - 1, b[2] - 1, b[3]
      end
    end
  end
  local pattern = first < 0 and search(mode)
  local state = { row, cursor[2], first, start, last, finish, pattern }
  if vim.deep_equal(page.state, state) then return end
  page.state = state
  -- Only mark the match under the cursor. Leave navigation, regex syntax
  -- and multi-line searches to Neovim. An in-progress pattern may be invalid.
  local match_end = 0
  if pattern and pattern ~= '' then
    local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
    local ok, match = pcall(vim.fn.matchstrpos, line, pattern, cursor[2], 1)
    if ok and match[2] == cursor[2] then match_end = vim.str_utfindex(line, 'utf-16', match[3], false) end
  end
  vim.rpcnotify(1, 'nagi_pdf_select', page.token, row, column(buf, row, cursor[2]),
    first, column(buf, first, start), last, column(buf, last, finish), match_end)
end

function pdf._watch(buf, page)
  -- Moving only the cursor can skip window redraw. Conversely, "iw" can
  -- change just the Visual anchor, with no cursor or mode change.
  local id = api.nvim_create_autocmd({ 'CursorMoved', 'ModeChanged', 'WinEnter' }, {
    buffer = buf, callback = function() sync(api.nvim_get_current_win(), buf) end,
  })
  if watching == 0 then
    api.nvim_set_decoration_provider(ns, {
      on_win = function(_, win, buffer)
        sync(win, buffer)
        return false
      end,
    })
  end
  watching = watching + 1
  page.attach = function(win, buffer)
    vim.wo[win][0].wrap = false
    sync(win, buffer)
  end
  page.close = function()
    api.nvim_del_autocmd(id)
    watching = watching - 1
    if watching == 0 then api.nvim_set_decoration_provider(ns, {}) end
  end
end

function nagi._pdf_click(token, row, col)
  local win, page = split.activate(token)
  if not win or not page.ready or row < 0 then return end
  local line = api.nvim_buf_get_lines(page.buf, row, row + 1, false)[1]
  if line then api.nvim_win_set_cursor(win, { row + 1, vim.str_byteindex(line, 'utf-16', col, false) }) end
end

---Display a local PDF in a right split. Neovim owns motions, searches and yanks.
---@param source string
---@return integer bufnr
function pdf.open(source)
  assert(type(source) == 'string' and source ~= '', 'expected a PDF file path')
  local path = vim.fn.fnamemodify(source, ':p')
  assert(vim.fn.filereadable(path) == 1, 'expected a readable PDF file')
  local buf = split.open('pdf', path, vim.fn.fnamemodify(path, ':t'))
  vim.bo[buf].readonly = true
  local page = split.get(buf, 'pdf')
  pdf._watch(buf, page)
  page.attach(page.win, buf)
  return buf
end

api.nvim_create_user_command('NagiPdf', function(opts)
  pdf.open(opts.fargs[1])
end, { nargs = 1, complete = 'file', desc = 'Open a local PDF in a native split' })

---Zoom the current PDF around the center of the window, or restore automatic fit.
---@param factor? number|'reset' Positive multiplier, defaults to 1.1.
---@return boolean handled
function pdf.zoom(factor)
  if factor == nil then factor = 1.1 end
  assert(factor == 'reset' or (type(factor) == 'number' and factor > 0 and factor < math.huge),
    'expected a positive zoom factor or reset')
  local page = split.get(api.nvim_get_current_buf(), 'pdf')
  if not page or not page.ready then return false end
  vim.rpcnotify(1, 'nagi_pdf_zoom', page.token, factor == 'reset' and 0 or factor)
  return true
end

api.nvim_create_user_command('NagiPdfZoom', function(opts)
  local arg = opts.fargs[1]
  pdf.zoom(tonumber(arg) or arg)
end, { nargs = '?', desc = 'Zoom the PDF by a factor, or reset to fit' })

return pdf
