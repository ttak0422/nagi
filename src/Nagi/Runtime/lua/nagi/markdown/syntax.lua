local api = vim.api
local M = { can_reveal = vim.fn.has('nvim-0.13') == 1 }

function M.register(buffers)
  -- Scope the extra injection patterns to buffers with preview enabled.
  vim.treesitter.query.add_predicate('nagi-preview?', function(_, _, buf)
    return buffers[buf] ~= nil and not buffers[buf].inline
  end)

  -- Neovim already injects diff. Only supply the optional language after "diff".
  vim.treesitter.query.add_directive('nagi-diff-language!', function(match, _, buf, args, metadata)
    local tree = buffers[buf].parser:trees()[1]
    if not tree then
      return
    end
    local row, col = match[args[2]][1]:start()
    local node = tree:root():named_descendant_for_range(row, col, row, col)
    while node and node:type() ~= 'fenced_code_block' do
      node = node:parent()
    end
    local info = node and node:field('info_string')[1]
    if not info then
      return
    end
    local lang = vim.treesitter.get_node_text(info, buf):match('^diff%s+([%w_+%.%-]+)')
    if lang and lang ~= 'diff' then
      metadata['injection.language'] = lang
    end
  end)
end

function M.highlights()
  -- Only add typography. Palette, backgrounds and link colors belong to the editor.
  api.nvim_set_hl(0, 'NagiStrong', { bold = true })
  api.nvim_set_hl(0, 'NagiEmphasis', { italic = true })
  api.nvim_set_hl(0, 'NagiStrike', { strikethrough = true })
  api.nvim_set_hl(0, 'NagiPreview', { nocombine = true })
  local raw = api.nvim_get_hl(0, { name = '@markup.raw.markdown_inline', link = false })
  local shade = vim.o.background == 'dark' and 0x303846 or 0xe9edf2
  api.nvim_set_hl(0, 'NagiInlineCode', { bg = raw.bg or shade })
  api.nvim_set_hl(0, 'NagiTableHeader', { bold = true })
  -- A separator background would mask CursorLine on virtual text overlays.
  local separator = api.nvim_get_hl(0, { name = 'WinSeparator', link = false })
  api.nvim_set_hl(0, 'NagiTableBorder', { fg = separator.fg })
  api.nvim_set_hl(0, 'NagiMetadata', { bg = shade })
  for level = 1, 6 do
    -- A link loses the distinct top/bottom names in the UI highlight metadata.
    local group = '@markup.heading.' .. level .. '.markdown'
    local attrs = api.nvim_get_hl(0, { name = group, link = false })
    -- Inherit the selection background, but not font traits from the
    -- source columns underneath the overlay. Hidden markup shifts them.
    attrs.nocombine = true
    for _, part in ipairs({ 'Top', 'Bottom' }) do
      api.nvim_set_hl(0, 'NagiHeading' .. part .. level, attrs)
    end
  end
end

-- A host can replace the Markdown injections with a fence-only query. The
-- cached parser ignores new options, so attach a separate tree for preview
-- in that case. Never replace global queries or edit the host parser.
function M.parser(buf)
  local ts = vim.treesitter
  local files = ts.query.get_files('markdown', 'injections')
  local parts = {}
  for _, path in ipairs(files) do
    parts[#parts + 1] = table.concat(vim.fn.readfile(path, 'b'), '\n')
  end
  local injections = table.concat(parts)
  if ts.query.get('markdown', 'injections') == ts.query.parse('markdown', injections) then
    return ts.get_parser(buf, 'markdown')
  end
  return ts._create_parser(buf, 'markdown', { injections = { markdown = injections } })
end

-- Keep fence lines in the grid: each carries one slice of the diagram.
-- Preserve conceal rules outside fences and leave injected languages untouched.
function M.attach(buf, state)
  state.parser:invalidate(true)
  local parts = {}
  for _, path in ipairs(vim.treesitter.query.get_files('markdown', 'highlights')) do
    local text = table.concat(vim.fn.readfile(path), '\n')
    parts[#parts + 1] = text:gsub('%b()', function(pattern)
      if not pattern:find('(fenced_code_block', 1, true) then
        return pattern
      end
      return pattern:gsub('%(#set!%s+conceal_lines%s+""%)', ''):gsub('%(#set!%s+conceal%s+""%)', '')
    end)
  end
  local queries = {
    markdown = table.concat(parts, '\n'),
  }
  if not M.can_reveal then
    -- Before Neovim 0.13 an extmark cannot undo Tree-sitter conceal.
    -- Let the per-window layout apply the inline query's conceal ranges.
    local inline = {}
    for _, path in ipairs(vim.treesitter.query.get_files('markdown_inline', 'highlights')) do
      local text = table.concat(vim.fn.readfile(path), '\n')
      inline[#inline + 1] = text:gsub('%(#set!%s+conceal%s+', '(#set! nagi_conceal ')
    end
    queries.markdown_inline = table.concat(inline, '\n')
  end
  state.highlighted = vim.treesitter.highlighter.active[buf] ~= nil
  vim.treesitter.stop(buf)
  state.highlighter = vim.treesitter.highlighter.new(state.parser, { queries = queries })
end

function M.detach(buf, state)
  state.parser:invalidate(true)
  if vim.treesitter.highlighter.active[buf] == state.highlighter then
    vim.treesitter.stop(buf)
    if state.highlighted then
      vim.treesitter.start(buf, 'markdown')
    end
  end
end

return M
