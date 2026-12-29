# 矢印に説明を付ける

矢印の `label` に文字列を指定します。1 行目は太字、改行（`\n`）の後は少し小さな文字で表示します。線と文字は同じ色です。`label` を省略すると矢印だけが残ります。

例えば、現在のバッファの先頭行が `hello world` なら、次の例で `hello` から `world` へ矢印を引けます。

```lua
nagi.annotations.replace("demo", {
  arrows = {{
    from = { range = { 0, 0, 0, 5 } },
    to   = { range = { 0, 6, 0, 11 } },
    label = "① send_to_claude\n依頼を渡す",
    color = { dark = "#87b5ff", light = "#315ab6" },
  }},
})
```

単語の間に余白がないときは上下に弧を描きます。離れた場所を結ぶときは矢印の途中に、`from` を省略して 1 か所を指すときは矢印の根元に説明が付きます。

画面の端やほかのラベルを避けて配置します。矢印が集まる場所では、線の途中にラベルの幅だけ空きを作ることもあります。長い行は末尾を省略し、置き場所がない場合はラベルを隠します。

## 追加・変更・解除

`replace` の第 1 引数は注釈のグループ名です。同じ名前を指定すると、そのグループの矢印がすべて置き換わります。別のグループや [単語の枠](marks.md) はそのまま残ります。指定に誤りがあれば、元のグループを維持してエラーを返します。

```lua
-- 先頭の hello だけを指す短い矢印に変更
nagi.annotations.replace("demo", {
  arrows = {{ to = { range = { 0, 0, 0, 5 } }, label = "ここから開始" }},
})

nagi.annotations.clear("demo")
```

`color` には `"#RRGGBB"`、RGB 整数、Neovim の色名、または `dark` と `light` の組を指定できます。省略時は背景に合わせたオレンジ色です。本文や検索履歴、カーソル位置は変わりません。ラベルの上でも元のビューをクリックできます。

## 分割をまたいで複数の矢印を引く

`buf` はバッファ番号です。省略時と `0` は現在のバッファを指します。`range` は `{ 開始行, 開始列, 終了行, 終了列 }` で、行と列は 0 始まり、列は UTF-8 のバイト数、終了位置は含みません。1 行に収まる空でない範囲を指定します。繰り返し使う位置は `ranges` に名前を付けて登録できます。

次の例では、左のバッファの先頭行に `muse`、3 行目に `dot`、右のバッファの 2 行目に `worker` があるとします。

```lua
local left, right = vim.fn.bufnr("clients.txt"), vim.fn.bufnr("server.txt")
nagi.annotations.replace("flow", {
  ranges = {
    worker = { buf = right, range = { 1, 0, 1, 6 } },
  },
  arrows = {
    { from = { buf = left, range = { 0, 0, 0, 4 } }, to = "worker", label = "① send_to_claude" },
    { from = "worker", to = { buf = left, range = { 2, 0, 2, 3 } }, label = "② fire\nAnthropic API" },
  },
})
```

テキストの位置は Neovim の extmark で管理します。編集やスクロールに追従し、指定した端点が見えなくなると線と説明を一緒に隠します。読み込み済みのバッファに戻ると再表示します。テキストバッファをアンロードすると、そこにつながる矢印を解除します。

同じ範囲が複数の分割に見える場合は、端点に `win = vim.api.nvim_get_current_win()` のように表示先を指定します。指定がなく表示先を絞れない間は矢印を隠します。

## 画像や PDF を指す

ファイルとして開いた画像では左上を `(0, 0)`、右下を `(1, 1)` とする相対座標を使います。PDF は読み込み完了後、抽出されたテキストの `range` を指定します。どちらも `from` と `to` に使えます。

```lua
-- 画像を開いているバッファで、右寄りの点を指す
nagi.annotations.replace("chart", {
  arrows = {{
    to = { kind = "image", u = 0.71, v = 0.50 },
    label = "③ 最大値\n05:30 の観測値",
  }},
})

-- 別の分割で開いた manual.pdf の先頭行が Alpha で始まる場合
local pdf = vim.fn.bufnr("manual.pdf")
nagi.annotations.replace("reference", {
  arrows = {{ to = { kind = "pdf", buf = pdf, range = { 0, 0, 0, 5 } }, label = "参照先" }},
})
```

Neovim 0.12 以降で、同じ Nagi ウィンドウ内の通常の分割が対象です。Markdown 内の埋め込み画像や Web ページ内の要素は指定できません。
