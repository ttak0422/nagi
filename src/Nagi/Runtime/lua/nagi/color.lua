local function rgb(value)
  if type(value) == 'string' then value = vim.api.nvim_get_color_by_name(value) end
  assert(type(value) == 'number' and value % 1 == 0 and value >= 0 and value <= 0xffffff,
    'expected a color name, #RRGGBB or a 24-bit RGB integer')
  return value
end

return function(value)
  if type(value) == 'table' then return { dark = rgb(value.dark), light = rgb(value.light) } end
  local color = rgb(value)
  return { dark = color, light = color }
end
