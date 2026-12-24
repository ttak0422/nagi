local api = vim.api
local split = require('nagi.split')
local media = {}
local handler

local function read(ev)
  local buf, path = ev.buf, ev.match
  if vim.fn.getftype(path) == '' then
    -- BufReadCmd also takes over the normal new-file path.
    api.nvim_exec_autocmds('BufNewFile', { buffer = buf, modeline = false })
    return
  end
  assert(vim.fn.filereadable(path) == 1, 'Cannot read ' .. path)
  local kind = path:lower():match('%.pdf$') and 'pdf' or 'image'
  if split.get(buf, kind) then return end
  local bo = vim.bo[buf]
  local saved = {}
  for _, name in ipairs({ 'buftype', 'bufhidden', 'swapfile', 'modeline', 'modifiable', 'readonly' }) do
    saved[name] = bo[name]
  end
  local page = split.attach(buf, kind, path, true)
  -- Keep the real buffer name for :b, %, the alternate file and :edit!.
  -- readonly alone would allow :write! to replace the original with text.
  bo.buftype, bo.bufhidden = 'nowrite', 'unload'
  bo.swapfile, bo.modeline = false, false
  bo.readonly, bo.modifiable = true, false
  if kind == 'pdf' then nagi.pdf._watch(buf, page) end
  local cleanup = page.close
  page.close = function()
    if cleanup then cleanup() end
    -- A subsequent read of the same buffer may no longer use this handler.
    bo.filetype = ''
    for name, value in pairs(saved) do bo[name] = value end
  end
  bo.filetype = 'nagi' .. kind
end

-- Match absolute local paths only, including when :edit was passed a
-- relative path. Leave URI readers (netrw, remote file systems) alone.
function media.configure(patterns)
  local matches = {}
  for _, pattern in ipairs(patterns) do
    local stem, ext = pattern:match('^(.-)%.([a-zA-Z]+)$')
    assert(ext and not stem:find('[,\n\r]') and vim.tbl_contains(media.defaults, '*.' .. ext:lower()),
      'unsupported media file pattern: ' .. pattern)
    if stem == '*' then stem = '/*'
    elseif not stem:find('/', 1, true) then stem = '/**/' .. stem end
    local suffix = ext:gsub('.', function(c) return '[' .. c:lower() .. c:upper() .. ']' end)
    matches[#matches + 1] = stem .. '.' .. suffix
  end
  local next_handler
  if #matches > 0 then
    next_handler = api.nvim_create_autocmd('BufReadCmd', {
      pattern = matches, callback = read, desc = 'Open local media in Nagi',
    })
  end
  if handler then api.nvim_del_autocmd(handler) end
  handler = next_handler
end

media.defaults = { '*.pdf', '*.png', '*.jpg', '*.jpeg', '*.gif', '*.webp' }
return media
