-- Loaded by --cmd before the user's init file. Channel 1 is the parent over stdio.
return function(code_colors, auto_markdown)
  vim.g.nagi = true
  _G.nagi = {}
  require('nagi.font')
  require('nagi.tag')
  nagi.web = require('nagi.web')
  require('nagi.markdown').setup(code_colors, auto_markdown)
end
