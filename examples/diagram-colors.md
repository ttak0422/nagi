# 図の配色

```mermaid
flowchart LR
    A[Frontend] -->|Request| B[Backend]
    B --> C[Database]
    style A fill:#e3f2fd
    style B fill:#fff3e0
    style C fill:#e8f5e9
```

```mermaid
flowchart LR
    A[未着手] --> B[作業中] --> C[完了]
    classDef active fill:#fff4b8,stroke:#967600
    classDef done fill:#175c35,color:#fff,stroke:#0f4526
    class B active
    class C done
```
