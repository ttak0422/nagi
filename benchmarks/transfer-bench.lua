-- Run with nix run . -- --clean -n -i NONE '+luafile benchmarks/transfer-bench.lua'
-- macOS arm64. The measured interval ends at TermResponse, before presentation.
local ffi = require('ffi')
ffi.cdef[[
int shm_open(const char *, int, ...);
int shm_unlink(const char *);
int close(int);
int ftruncate(int, int64_t);
void *mmap(void *,size_t,int,int,int,int64_t);
int munmap(void *,size_t);
]]
local C = ffi.C

local function create(name, pixels)
  local fd = C.shm_open(name, 0xA02, ffi.new('int', 384)) -- O_CREAT | O_EXCL | O_RDWR, 0600
  assert(fd >= 0, ffi.errno())
  local ok = C.ftruncate(fd, #pixels) == 0
  local ptr = ok and C.mmap(nil, #pixels, 3, 1, fd, 0)
  C.close(fd)
  if not ptr or ptr == ffi.cast('void *', -1) then
    C.shm_unlink(name)
    error('could not create shared mapping')
  end
  ffi.copy(ptr, pixels, #pixels)
  C.munmap(ptr, #pixels)
end

local id, reply = 300, nil
vim.api.nvim_create_autocmd('TermResponse', {
  callback = function(ev)
    local rid, status = ev.data.sequence:match('i=(%d+);([^\027]+)')
    if tonumber(rid) == id then reply = status end
  end,
})

local function send(medium, w, h, pixels)
  id, reply = id + 1, nil
  local name = '/nagi' .. vim.fn.getpid() .. '_' .. id
  local start = vim.uv.hrtime()
  local header = ('a=t,f=32,i=%d,s=%d,v=%d,t=%s'):format(id,w,h,medium)
  if medium == 's' then create(name, pixels) end
  local encoded = vim.base64.encode(medium == 's' and name or pixels)
  for pos = 1, #encoded, 4096 do
    local more = pos+4096 > #encoded and '0' or '1'
    vim.api.nvim_ui_send('\27_G' .. (pos == 1 and header .. ',' or '') ..
      'm=' .. more .. ';' .. encoded:sub(pos,pos+4095) .. '\27\\')
  end
  vim.wait(5000, function() return reply ~= nil end, 1)
  local ms = (vim.uv.hrtime()-start)*1e-6
  if medium == 's' then assert(C.shm_unlink(name) ~= 0, 'SHM not released') end
  assert(reply == 'OK', reply or 'timeout')
  vim.api.nvim_ui_send('\27_Ga=d,d=I,i=' .. id .. ',q=2\27\\')
  return ms
end

local function bench()
  for _, size in ipairs({{16,16},{640,360}}) do
    local w,h = unpack(size)
    local pixels = ('\255\128\0\255'):rep(w*h)
    local times = {d={},s={}}
    for i = 0,10 do
      for _,m in ipairs(i%2 == 0 and {'d','s'} or {'s','d'}) do
        local ms = send(m,w,h,pixels)
        if i > 0 then table.insert(times[m],ms) end
      end
    end
    for _,m in ipairs({'d','s'}) do
      local t = times[m]
      table.sort(t)
      io.stderr:write(('%dx%d t=%s n=10 median %.3f ms [%.3f, %.3f]\n'):format(
        w,h,m,(t[5]+t[6])/2,t[1],t[10]))
    end
  end
end

vim.defer_fn(function()
  local ok,err = pcall(bench)
  if not ok then io.stderr:write(tostring(err)..'\n') end
  vim.cmd(ok and 'qa!' or 'cquit 1')
end,300)
