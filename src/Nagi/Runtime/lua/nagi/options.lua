-- Keep the proxy empty so every assignment goes through __newindex.
local padding = { 'top', 'bottom', 'right', 'left' }
local fields = {
  window_padding = padding,
  crt_padding = padding,
  markdown_heading_scale = { 'h1', 'h2', 'h3', 'h4', 'h5', 'h6' },
}

return function(defaults)
  local values = vim.deepcopy(defaults)
  local function check(name)
    assert(defaults[name] ~= nil, 'unknown nagi.g option: ' .. tostring(name))
  end

  return setmetatable({}, {
    __index = function(_, name)
      check(name)
      local value = values[name]
      return type(value) == 'table' and vim.deepcopy(value) or value
    end,
    __newindex = function(_, name, value)
      check(name)
      if value == nil then value = defaults[name] end
      local message = 'invalid value for nagi.g.' .. name
      local wire = value
      if name == 'background_image' then
        assert(type(value) == 'string' and not value:find('%z'), message)
        if value ~= '' then value = vim.fn.fnamemodify(value, ':p') end
        wire = value
      elseif name == 'media_file_patterns' then
        assert(type(value) == 'table' and vim.islist(value), message)
        for _, pattern in ipairs(value) do assert(type(pattern) == 'string', message) end
        value = vim.deepcopy(value)
      elseif fields[name] then
        assert(type(value) == 'table', message)
        local merged = vim.deepcopy(values[name])
        for key, item in pairs(value) do
          assert(merged[key] ~= nil and type(item) == 'number', message)
          merged[key] = item
        end
        value, wire = merged, {}
        for i, key in ipairs(fields[name]) do wire[i] = value[key] end
      elseif (name == 'scroll_easing' or name == 'cursor_easing') and type(value) == 'table' then
        assert(vim.islist(value) and #value == 4, message)
        for i = 1, 4 do assert(type(value[i]) == 'number', message) end
        value = vim.deepcopy(value)
      elseif type(defaults[name]) == 'boolean' then
        assert(type(value) == 'boolean', message)
      else
        assert(type(value) == 'string' or type(value) == 'number', message)
      end
      if vim.deep_equal(values[name], value) then return end
      if name == 'media_file_patterns' then
        require('nagi.media').configure(value)
      elseif name ~= 'markdown_auto' then
        assert(vim.rpcrequest(1, 'nagi_set_option', name, wire), message)
      end
      values[name] = value
    end,
  })
end
