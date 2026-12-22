-- Loaded by --cmd before the user's init file. Channel 1 is the parent over stdio.
return function(code_colors, auto_markdown, optimize_scroll)
  vim.g.nagi = true
  _G.nagi = {}

  function nagi.toggle_fullscreen()
    vim.rpcnotify(1, 'nagi_toggle_fullscreen')
  end

  vim.api.nvim_create_user_command('NagiToggleFullscreen', nagi.toggle_fullscreen,
    { desc = 'Toggle macOS full screen' })

  require('nagi.font')
  require('nagi.tag')
  nagi.web = require('nagi.web')
  require('nagi.markdown').setup(code_colors, auto_markdown, optimize_scroll)
end
