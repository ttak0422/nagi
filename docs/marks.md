# 同じ単語を枠で囲む

Nagi で `hello` にカーソルを合わせて `:NagiMark` を実行すると、現在のバッファにあるすべての `hello` に枠が付きます。もう一度いずれかの `hello` で実行すると、その単語の枠がすべて消えます。カーソルを別の単語へ動かしても、最初の枠は残ります。

| 操作 | 結果 |
| --- | --- |
| `:NagiMark` | カーソル下の単語をマーク、または解除します。空白や区切り記号の上では何もしません。 |
| `:NagiMark hello` | カーソルを動かさずに `hello` の枠を切り替えます。 |
| `:NagiMarkClear` | 現在のバッファでマークした単語をすべて解除します。 |

大文字と小文字を区別し、Neovim の [単語境界](https://neovim.io/doc/user/pattern/#%2F%5C%3C) とバッファごとの `'iskeyword'` を使います。標準設定では `hello()` やコメント内の `hello` が対象です。`Hello`、`hello_world`、`helloworld` は対象外です。検索パターン、検索履歴、本文は変わりません。

同じバッファを複数の分割に開くと、それぞれの表示位置で枠が付きます。見えている範囲を再描画するときに一致箇所を求めるため、追記や削除にも追従します。折り返した単語は表示行ごとに囲みます。別のバッファに切り替えても、元のバッファが読み込まれている間はマークを維持します。アンロード時に解除します。

## Lua から使う

枠で囲んだ単語どうしを [説明付きの矢印](arrows.md) で結ぶこともできます。

AI エージェントなどから同じ単語を繰り返し指定する場合は `add` を使います。すでにマーク済みの単語に色を指定すると、その単語の枠だけが変わります。色を省略すると、指定済みの色を維持します。

### 単語ごとに枠色を選ぶ

```lua
nagi.mark.add("hello",       { color = "#ffbb57" })
nagi.mark.add("greeting",    { color = "#7dc5ff" })
nagi.mark.add("hello_world", { color = "#ff829b" })
```

`color` には `"#RRGGBB"`、RGB 整数（`0xffbb57`）、Neovim の色名（`"orange"`）が使えます。ダークテーマとライトテーマで色を変える場合は `dark` と `light` の両方を指定します。`'background'` を切り替えると、表示中の枠にも反映されます。

```lua
local accent = { dark = "#ffbb57", light = "#a45400" }
nagi.mark.add("hello", { color = accent })
nagi.mark.toggle({ color = accent })  -- カーソル下の単語をマーク・解除
nagi.mark.add("hello", { color = "default" })  -- この単語を共通の枠色に戻す
```

### 共通の枠色を変える

`set_default_color` はすべてのバッファで、色を個別に指定していない枠に適用されます。`:NagiMark` で付けた枠にも反映されます。設定はカラースキームを切り替えても維持されます。

```lua
nagi.mark.set_default_color({ dark = "#65dfc6", light = "#007568" })
nagi.mark.set_default_color("#ffbb57")  -- 背景にかかわらず同じ色
nagi.mark.set_default_color(nil)        -- Nagi の初期配色に戻す
```

カラースキーム側から共通の枠色を設定する場合は、`NagiMark` グループの `sp` を指定できます。`set_default_color` で色を指定している間は、カラースキームの読み込み時にその指定が優先されます。

### バッファを指定する

バッファ番号を省略すると現在のバッファが対象になります。別のバッファに同じ単語があっても、独立した色を指定できます。

```lua
local buf = vim.api.nvim_get_current_buf()
nagi.mark.add("hello", buf)
nagi.mark.add("世界", { buf = buf, color = "#7dc5ff" })
nagi.mark.remove("hello", buf)
nagi.mark.clear(buf)
```

### 特定の範囲だけを囲む

専用の名前空間に `NagiMark` グループの [extmark](https://neovim.io/doc/user/api/#nvim_buf_set_extmark()) を置くと、共通の枠色で指定範囲を囲めます。次の例は先頭行が `hello world` のときに、その行の `hello` だけを囲みます。行と列は 0 始まりで、列は UTF-8 バイト単位、終了列は範囲に含みません。

```lua
local ns = vim.api.nvim_create_namespace("agent-search")
local buf = vim.api.nvim_get_current_buf()
local id = vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
  end_col = 5, hl_group = "NagiMark", priority = 1, invalidate = true,
})
-- この枠は作成した側で解除する
-- vim.api.nvim_buf_del_extmark(buf, ns, id)
```

## キー割り当て

既定のキー割り当てはありません。次の例では `<leader>m` で共通の枠色、`<leader>M` でオレンジ色を使います。どちらもマーク済みの単語の上で実行すると解除します。

```lua
if vim.g.nagi then
  vim.keymap.set("n", "<leader>m", nagi.mark.toggle)
  vim.keymap.set("n", "<leader>M", function()
    nagi.mark.toggle({ color = "#ffbb57" })
  end)
end
```

Neovim 0.12 以降の [描画範囲の通知](https://neovim.io/doc/user/api/#nvim_set_decoration_provider()) を使います。枠は Nagi が描きます。画像や PDF の内容には適用しません。
