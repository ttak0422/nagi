# CRT 表示の余白

CRT を有効にすると、通常の `[window_padding]` から `[effects.crt.padding]` に切り替わります。CRT 用の余白は四辺とも既定で 0 ピクセルです。シェーダーが描く縁だけで十分な場合は、余白の設定を省略できます。

たとえば `~/.config/nagi/config.toml` に次のように書くと、通常時は左右に 12 ピクセル、CRT 表示では左右に 2 ピクセルの余白が付きます。

```toml
[window_padding]
left = 12
right = 12

[effects.crt]
enabled = true

[effects.crt.padding]
left = 2
right = 2
```

`top`、`bottom`、`right`、`left` には 0 以上の整数を指定します。省略した辺は 0 です。

起動中は `:NagiToggleCrt` で表示を切り替えられます。各モードの余白は個別に保持されます。Lua で一部の辺だけ変更すると、ほかの辺は現在の値を保ちます。

```vim
:lua nagi.g.crt_padding = { top = 4, bottom = 4 }
:lua nagi.g.crt_padding = nil
```

2 行目で CRT の四辺を起動時の値に戻します。通常時の余白は `nagi.g.window_padding` で変更できます。
