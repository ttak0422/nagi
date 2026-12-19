---
title: Markdown in Nagi
preview: true
---

NAGI  /  MARKDOWN     [Inline SVG](#inline-svg)  [Diff](#diff)  [Flowchart](#flowchart)  [Sequence diagram](#sequence-diagram)

# Image

![Nagi mark with construction lines](assets/construction.svg){width=880}

## Inline SVG

![Wave icon and readings with time tags](assets/inline-svg.png){width=370}

```lua:readings.lua
vim.cmd.new()
local rows = { 'Wave height', '', '  North Cape    0.82 m',
               '  Cove          0.15 m', '  Harbor        0.07 m' }
vim.api.nvim_buf_set_lines(0, 0, -1, false, rows)

nagi.svg(0, 0, 0, {
  width = 4,
  source = [[<svg xmlns="http://www.w3.org/2000/svg" width="80" height="48">
    <path d="M4 17 Q13 5 22 17 T40 17 T58 17 M4 31 Q13 19 22 31 T40 31 T58 31"
      stroke="#65dfcd" stroke-width="4" stroke-linecap="round" fill="none"/>
  </svg>]],
})

for i, time in ipairs({ '05:30', '06:00', '06:30' }) do
  nagi.tag(0, i + 1, 0, { text = time, foreground = '#65dfcd', radius = 9 })
end
```

### Diff

```diff lua
@@ -14,3 +14,3 @@
 for i, time in ipairs({ '05:30', '06:00', '06:30' }) do
-  nagi.tag(0, i + 1, 0, { text = time, foreground = '#65dfcd', radius = 9 })
+  nagi.tag(0, i + 1, 0, { text = time, foreground = '#ffb478', radius = 9 })
 end
```

# Mermaid

## Flowchart

```mermaid
flowchart LR
    A[Markdown] --> B{Editor mode}
    B -->|Insert| C[Source]
    B -->|Normal| D[Preview]
    style C fill:#ffdfba,stroke:#d2702b,color:#713402
    style D fill:#12667b,stroke:#219eaa,color:#ffffff
```

## Sequence diagram

```mermaid
sequenceDiagram
    participant E as Neovim
    participant N as Nagi
    E->>N: Send the diagram source
    N-->>E: Return image dimensions
    E->>N: Reserve rows for the image
```
