-- Optional init.lua example. Label the first line with the file's local
-- modification time, without changing the Markdown or its undo history.
if not vim.g.nagi or vim.fn.exists('#NagiArticleUpdated') == 1 then return end

local api = vim.api
local remove = {}
local function refresh(ev)
  local buf = ev.buf
  if remove[buf] then
    remove[buf]()
    remove[buf] = nil
  end
  if ev.event == 'BufUnload' or vim.bo[buf].filetype ~= 'markdown' or vim.bo[buf].buftype ~= '' then return end
  local path = api.nvim_buf_get_name(buf)
  local stat = path ~= '' and vim.uv.fs_stat(path)
  if not stat or stat.type ~= 'file' then return end
  remove[buf] = nagi.tag(buf, 0, 0, {
    text = os.date('更新 %Y-%m-%d %H:%M', stat.mtime.sec),
    virt_text_pos = 'eol',
    right_gravity = false,
  })
end

api.nvim_create_autocmd({ 'FileType', 'BufReadPost', 'BufWritePost', 'BufFilePost', 'BufUnload' }, {
  group = api.nvim_create_augroup('NagiArticleUpdated', {}),
  callback = refresh,
})
refresh({ buf = api.nvim_get_current_buf() })
