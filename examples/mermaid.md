# 描画の流れ

図の上で i を押すとコードを編集できます。Esc で図に戻ります。

```mermaid
flowchart LR
    A[Markdown] --> B{編集モード}
    B -->|Insert| C[コード]
    B -->|Normal| D[図]
```

## 更新のタイミング

```mermaid
sequenceDiagram
    participant E as Editor
    participant R as Renderer
    E->>R: Markdown
    R-->>E: Preview
```

```lua:hello
print("test")
```
