# Nagi の背景画像

`~/.config/nagi/config.toml` に次の設定を追加して Nagi を起動します。`XDG_CONFIG_HOME` に絶対パスを設定している場合は、その下の `nagi/config.toml` を使います。

```toml
[background]
image = "~/Pictures/wallpaper.jpg"
opacity = 0.15
fit = "cover"
position = "center"
```

`image` だけで有効になります。ほかの 3 項目は上の値が初期値です。絶対パス、`~/`、設定ファイルからの相対パスが使えます。PNG や JPEG など macOS の ImageIO で読めるローカル画像に対応し、アニメーション画像は最初のフレームを表示します。画像を省略するか `image = ""` にすると無効です。

## 構図を選ぶ

| `fit` | 表示方法 | 向いている用途 |
| --- | --- | --- |
| `cover` | 縦横比を保って表示領域を埋め、はみ出す部分を切り取る | 写真を余白なく敷く |
| `contain` | 縦横比を保って画像全体を収める。余白にはテーマの背景色を使う | 絵の端まで見せる |
| `none` | 拡大縮小せず、画像の 1 ピクセルを描画面の 1 ピクセルに合わせる | 小さなロゴを隅に置く |
| `stretch` | 縦横を別々に伸縮して表示領域に合わせる | グラデーションなど形が気にならない画像 |
| `tile` | 原寸の画像を縦横に繰り返す | 継ぎ目のない模様 |

`position` は配置の基準点です。`cover` で写真の上側を残すなら `top-center`、`none` で右下にロゴを置くなら `bottom-right` を選びます。

| 左 | 中央 | 右 |
| --- | --- | --- |
| `top-left` | `top-center` | `top-right` |
| `center-left` | `center` | `center-right` |
| `bottom-left` | `bottom-center` | `bottom-right` |

Nagi は表示領域の幅と高さをそれぞれ画像の幅と高さで割り、`cover` では大きい方、`contain` では小さい方を両軸の倍率に使います。たとえば 1600 × 900 の写真を 1200 × 900 の領域に中央配置すると、`cover` では左右が 200 ピクセルずつ切れます。`contain` では 1200 × 675 に縮小され、上下に合計 225 ピクセルの余白が残ります。ウインドウを縦長にしても同じ計算で配置が決まります。

## 文字の読みやすさを調整する

`opacity` は 0 から 1 の範囲で画像の不透明度を指定します。0 ならテーマの背景色だけが見え、1 なら画像本来の濃さになります。画像自体のアルファ値にも掛かるため、不透明度が 50% の部分は `opacity = 0.2` で 10% になります。文字、カーソル、個別に背景色を指定したハイライト、ウインドウ自体の不透明度は変わりません。

背景は編集グリッド全体を基準に配置します。画面を分割したり、片方をスクロール・ズームしたりしても位置は変わりません。フローティングウインドウと外側の `window_padding` には通常の背景色が残ります。

## 起動中に試す

Nagi の Neovim で `:lua` から変更できます。Lua の相対パスは Neovim のカレントディレクトリが基準です。

```vim
:lua nagi.g.background_image = '~/Pictures/wallpaper.jpg'
:lua nagi.g.background_fit = 'contain'
:lua nagi.g.background_position = 'top-center'
:lua nagi.g.background_opacity = 0.25
```

`nagi.g.background_image = ''` で画像を外せます。各項目に `nil` を代入すると、その項目だけ起動時の値に戻ります。起動時に画像が読めない場合は通常の背景で起動し、表示中の画像を読めないファイルに変更した場合は元の画像を維持します。

## 参考にした設定

[WezTerm の background](https://wezterm.org/config/lua/config/background.html) は画像のアルファ値に不透明度を掛け、拡大縮小や位置を個別に指定できます。[macOS の壁紙設定](https://support.apple.com/ja-jp/guide/mac-help/mchlp3013/mac) でも画像のサイズと位置を選べます。Nagi ではこれらの使い方を踏まえ、[Ghostty の背景画像設定](https://ghostty.org/docs/config/reference#background-image-fit) と同じく、表示方法と 9 通りの配置を独立して指定できるようにしました。
