# タグと SVG

Nagi のリポジトリ直下で次のコマンドを実行すると、別のウィンドウにデモが開きます。

```vim
:luafile examples/tags.lua
```

[波の観測記録](preview.md)と同じ観測値を使っています。波のアイコンの下に、観測時刻と地点ごとの波高が並びます。
波高の横の `m ⇄ cm` をクリックすると、北の岬の表示が `0.82 m` から `82 cm` に変わります。もう一度クリックすると元に戻ります。

## ラベルを付ける

次の例では現在のバッファの先頭にラベルを付けます。元のテキストは変わりません。

```lua
local remove = nagi.tag(0, 0, 0, {
  text = '05:30',
  foreground = '#219eaa',
  padding = 1,
  radius = 8,
})

-- ラベルを消すときに呼びます。
-- remove()
```

引数はバッファ番号、行、列、オプションの順です。行と列は 0 始まりで、列はバイト単位です。
左右の余白はセル単位です。`background` を省略すると枠線だけが描かれます。

## クリックに応答する

```lua
nagi.tag(0, 0, 0, {
  text = 'm ⇄ cm',
  foreground = '#ffffff',
  background = '#12667b',
  on_click = function(buf, row, col)
    print('クリックした行', row + 1)
  end,
})
```

タグの前に行を挿入してからクリックすると、移動後の位置がコールバックに渡ります。

## SVG を添える

```lua
nagi.svg(0, 0, 0, {
  width = 3,
  source = [[<svg xmlns="http://www.w3.org/2000/svg" width="60" height="36">
    <path d="M3 13 Q12 3 21 13 T39 13 T57 13 M3 25 Q12 15 21 25 T39 25 T57 25"
      fill="none" stroke="#219eaa" stroke-width="4" stroke-linecap="round"/>
  </svg>]],
})
```

高さは 1 行です。幅を省略すると画像の縦横比からセル数を決めます。
