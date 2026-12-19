; extends

; Use the diff grammar to exclude the change marker and hunk headers.
([(addition) (deletion) (context)] @injection.content
  (#nagi-preview?)
  (#nagi-diff-language! @injection.content)
  (#offset! @injection.content 0 1 0 0))
