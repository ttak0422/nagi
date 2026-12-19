; extends

; Strip the filename from a language:filename fence for Neovim's injector.
((fenced_code_block
  (info_string (language) @injection.language)
  (code_fence_content) @injection.content)
  (#lua-match? @injection.language "^[%w_+%.%-]+:")
  (#nagi-preview?)
  (#gsub! @injection.language ":.*$" ""))
