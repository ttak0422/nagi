# Nagi の Markdown プレビュー

Markdown ファイルを開いて `:NagiMarkdown` を実行すると、プレビューの有効・無効を切り替えられます。

## 表の折り返し行を移動する

Nagi は移動キーを割り当てません。次の例を Neovim の `after/ftplugin/markdown.lua` に置くと、未設定のキーで、列幅に合わせた折り返しとセル内の `<br>` の両方を上下に移動できます。

```lua
if not vim.g.nagi then return end

for key, direction in pairs({ j = 'down', k = 'up', gj = 'down', gk = 'up' }) do
  if vim.fn.mapcheck(key, 'n') == '' then
    vim.keymap.set('n', key, function()
      return nagi.markdown.scroll_key(direction, #key == 2) or key
    end, { buffer = true, expr = true, silent = true })
  end
end
```

通常の文章では `j` / `k` はバッファの行、`gj` / `gk` は画面上の行を移動します。`2j` などの回数指定は Neovim に任せます。既に `j` を `gj` に割り当てている場合は、既存の式マッピングで `nagi.markdown.scroll_key('down') or 'gj'` を返します。上方向は `'up'` と `'gk'` を使います。

## 編集中と選択中の表示

- Insert・Replace モードでは、カーソル行に Markdown の記号を表示します。Normal モードに戻ると、その場でプレビューが復帰します。
- Visual モードでは、文字・行・矩形のどの選択でも、カーソル行を生文字で表示します。カーソルを動かすと、前の行は選択範囲に残っていてもプレビューに戻ります。
- 表の中では、罫線と列の幅をそろえる処理を表全体で切り替えます。編集中や選択中は別のセルの `**` やリンク先も読めます。
- リストの `- **太字**` はプレビューで「• **太字**」と表示します。箇条書きの記号、チェックボックス、引用記号の直後にタブがある場合も、元のタブ位置を保ちます。

## ファイルの最終更新日時を表示する

[設定例](../scripts/markdown-updated.lua) を読み込むと、保存済みの Markdown ファイルの先頭行の末尾に「更新 2026-12-29 19:30」のようなラベルが付きます。リポジトリのルートで Nagi を起動した場合は、次のコマンドで試せます。

```vim
:luafile scripts/markdown-updated.lua
```

常に使う場合は、設定例を Neovim の設定ディレクトリの `lua/markdown-updated.lua` に置き、`init.lua` に次の行を追加します。

```lua
if vim.g.nagi then require('markdown-updated') end
```

日時はファイルの更新時刻をローカル時刻で表示します。保存や再読み込みで更新され、未保存の編集には追従しません。ラベルは `nagi.tag` で表示するため、本文には書き込まれず、プレビューをオフにしても表示されます。
