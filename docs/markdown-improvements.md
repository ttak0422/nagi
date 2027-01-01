# Nagi の Markdown プレビュー

Markdown ファイルを開いて `:NagiMarkdown` を実行すると、プレビューの有効・無効を切り替えられます。

## チャットのコードブロックをプレビューする

Neovim のチャット用バッファで `:NagiInline` を実行すると、言語名を指定したコードブロックをプレビューできます。もう一度実行すると元の表示に戻ります。読み取り専用や `nofile` のバッファにも対応します。ターミナルバッファは対象外です。

Neovim 0.13 と `markdown`、`markdown_inline` の Tree-sitter パーサーを使います。プレビュー中も本文、ファイルタイプ、キーマップ、プラグインの Tree-sitter ハイライトを維持します。ウィンドウの `conceallevel` と `concealcursor` はプレビューを終了すると元に戻ります。

次の言語名は `:NagiInline` と `:NagiMarkdown` の両方で使えます。バッククォートとチルダのどちらで囲んでも、終了の区切りが届くまで生成途中のテキストをそのまま表示します。

| 言語名 | プレビュー |
| --- | --- |
| `markdown`、`md` | 見出し、リスト、表、強調、内部の図や数式など |
| `mermaid` | 図 |
| `math` | 別行立ての数式 |
| `svg` | 静止画 |
| `html` | テキスト、表、インライン CSS の一部を反映した静的なレイアウト |

HTML プレビューではスクリプト、イベントハンドラー、外部リソース、スタイルシート、リンク先を無視します。言語名を指定していない本文中の HTML はテキストのままです。インラインモードでは Markdown の画像記法からローカルファイルや URL を読み込みません。図、数式、SVG、HTML は区切りを含めて 128 行、内容は 32 KiB までです。描画できない場合は元のテキストを表示します。

自動でプレビューするには、次の `agentchat` をチャット用バッファのファイルタイプに置き換えます。ファイルタイプは `:setlocal filetype?` で確認できます。

```lua
if vim.g.nagi then
  vim.api.nvim_create_autocmd('FileType', {
    pattern = 'agentchat',
    callback = function(ev) nagi.render(ev.buf) end,
  })
end
```

### 返信だけをプレビューする

バッファ全体を対象にすると、質問やツールの出力に含まれるコードブロックもプレビューされます。返信の行だけを選択して `:'<,'>NagiInline` を実行すると、その範囲にあるコードブロックだけを検出します。返信全体を Markdown として扱う場合は `:'<,'>NagiInline markdown`、6 行分を図として扱う場合は `:12,17NagiInline mermaid` のように指定します。

プラグインからは `nagi.render` に 1 つの範囲、または重ならない範囲を行順に並べたリストを渡せます。行番号は 0 から始まり、`end_row` の行は含みません。次の例では最初の返信全体を Markdown として扱い、次の返信では区切りが閉じたコードブロックだけをプレビューします。

```lua
nagi.render(0, {
  { start_row = 2, end_row = 8, filetype = 'markdown' },
  { start_row = 12, end_row = 20, filetype = 'fences' },
})
```

先頭の引数 `0` は現在のバッファです。範囲の手前に行を挿入するとプレビューも移動します。返信の末尾への追記、境界行の置き換え、会話の再生成を行った場合は、最新の範囲をまとめて渡し直してください。呼び出すたびに指定した範囲全体を置き換えます。`nagi.render(0, {})` で解除できます。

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
