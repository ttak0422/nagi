-- Loaded by --cmd before the user's init file. Channel 1 is the parent over stdio.
return function(code_colors, options)
  vim.g.nagi = true
  _G.nagi = {}
  local media = require('nagi.media')
  options.media_file_patterns = media.defaults
  nagi.g = require('nagi.options')(options)

  function nagi.toggle_fullscreen()
    vim.rpcnotify(1, 'nagi_toggle_fullscreen')
  end

  vim.api.nvim_create_user_command('NagiToggleFullscreen', nagi.toggle_fullscreen,
    { desc = 'Toggle macOS full screen' })

  function nagi.toggle_crt()
    nagi.g.crt_enabled = not nagi.g.crt_enabled
  end

  vim.api.nvim_create_user_command('NagiToggleCrt', nagi.toggle_crt,
    { desc = 'Toggle CRT display effects' })

  -- win_viewport can report a scroll across two buffers sharing a window.
  vim.api.nvim_create_autocmd('BufWinEnter', { callback = function()
    vim.rpcnotify(1, 'nagi_buffer_entered', vim.api.nvim_get_current_win())
  end })

  require('nagi.font')
  require('nagi.tag')
  nagi.mark = require('nagi.mark')
  nagi.annotations = require('nagi.annotations')
  nagi.web = require('nagi.web')
  nagi.pdf = require('nagi.pdf')
  media.configure(nagi.g.media_file_patterns)
  require('nagi.markdown').setup(code_colors, nagi.g)
end
