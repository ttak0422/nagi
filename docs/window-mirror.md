# 開いているウィンドウを Nagi に映す

`:NagiMirror` で、macOS の共有ピッカーから選んだウィンドウを Neovim の右分割に表示します。ブラウザでログイン済みなら、そのまま同じページが映ります。Nagi はブラウザを起動せず、プロファイルの複製や Cookie の読み出しも行いません。`:NagiWeb` は引き続き独立した WebKit のデータストアを使います。

| モード | 必要なもの | 操作する場所 |
| --- | --- | --- |
| 閲覧（既定） | macOS 14 以降 | 元のアプリ |
| 操作 | macOS 15.2 以降、Chrome または Edge、Nagi Mirror 拡張機能と中継プログラム | Nagi に映ったページ内 |

## 閲覧する

1. ブラウザで対象のページを開きます。**同じウィンドウでタブを切り替えると、切り替え先も表示されます。** 見せたいタブだけ別ウィンドウに移しておくと安心です。
2. Nagi で `:NagiMirror` を実行し、**Choose Window…** をクリックします。macOS の共有ピッカーで対象のウィンドウを 1 つ選びます。
3. 閲覧中はキー入力が Neovim に届きます。macOS 15.2 以降で共有元を判別できた場合、**Show App** または映像のダブルクリックで元のアプリに戻れます。同じアプリに複数のウィンドウがある場合は、切り替え先を確認してください。
4. **Stop** で共有を停止します。分割を閉じたり、別の Neovim タブに移ったりしても共有は止まります。元のブラウザは開いたままです。

Lua では `local buf = nagi.web.mirror()` でバッファ番号を取得できます。ミラーは同時に 1 つまでで、再実行すると既存の分割に移動します。

## Chrome や Edge を Nagi から操作する

### 初回の設定

閲覧だけなら設定は不要です。操作には [debugger](https://developer.chrome.com/docs/extensions/reference/api/debugger) という強い権限を持つ拡張機能を使います。信頼できるコードだけを読み込み、管理対象のブラウザでは組織のポリシーを確認してください。

1. Xcode Command Line Tools または C コンパイラのある環境で、リポジトリのルートから `sh browser/install-host.sh chrome` を実行します。Edge を使う場合は `sh browser/install-host.sh edge` です。選んだブラウザ用に、このユーザーの [Native Messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging) ホストを登録します。
2. Chrome の `chrome://extensions` または Edge の `edge://extensions` で開発者モードを有効にし、「パッケージ化されていない拡張機能を読み込む」から `browser/extension` フォルダを選択します。読み込んだフォルダはそのまま残してください。
3. ツールバーから **Nagi Mirror** を選べることを確認します。登録する拡張機能の ID は `banblhplmkkcacboiaolabcgdnecefeh` です。

### 接続と切断

1. HTTP または HTTPS のページを、タブが 1 枚だけの通常ウィンドウで開きます。すでに開いているタブはタブバーからドラッグして別ウィンドウに移せます。Nagi はタブを複製しません。全画面や最大化を解除し、サイドパネル、縦型タブ、ドッキングした開発者ツールを閉じてください。
2. 閲覧の手順でそのウィンドウを映します。**Control** を押し、60 秒以内に同じウィンドウのツールバーで **Nagi Mirror** をクリックします。**Control** は macOS から Chrome または Edge のウィンドウを識別できたときだけ表示されます。
3. 接続するとブラウザにデバッグ中の表示が出ます。元のウィンドウは Nagi の背面に収まる大きさと位置に移ります。Nagi が手前に戻らないときは ⌘Tab で切り替えてください。
4. ミラーのページ内をクリックすると文字を入力できます。左クリック、ドラッグ、スクロール、IME の確定文字、⌘V によるテキストの貼り付け、矢印キー、Enter、Tab、削除キーなどに対応します。文字入力と貼り付けは 1 回 4,096 UTF-16 コード単位までです。ページ遷移後は入力先をもう一度クリックしてください。Esc で Neovim に入力を戻せます。
5. **Disconnect** または拡張機能の再クリックで閲覧に戻ります。タブの追加や切り替え、ブラウザの移動やリサイズ、デバッガーの切断でも操作を終了します。切断時に自分で配置を変更していなければ、元の位置と大きさへの復元を試みます。映像も止めるには **Stop** を押します。

接続待ちが時間切れになる場合は拡張機能のアイコンにポインタを合わせてエラーを確認してください。

### 同じページをブラウザで操作する

- **⌘Tab で一時的に切り替える**と、接続したままブラウザを直接操作できます。Nagi に戻ったときは Neovim にキー入力が届きます。ミラー内の入力を再開するには、もう一度ページをクリックします。
- 操作中に **Show Window** を押すと、拡張機能がデバッガーを切断し、共有していたウィンドウを元の位置と大きさに戻して前面に出します。ミラーは閲覧を続けます。ブラウザのメニューや別ウィンドウの認証画面、macOS のパスキーなどを使うときに便利です。操作を再開するには再度 **Control** で接続してください。

閲覧中の **Show App** はアプリ単位の切り替えです。複数のウィンドウから共有元を指定して前面に出せるのは、拡張機能と接続した操作中だけです。

### 削除する

接続を切り、ブラウザの拡張機能一覧から Nagi Mirror を削除します。中継プログラムと登録ファイルを削除するには、次のディレクトリ内の `io.github.ttak0422.nagi.mirror` と `io.github.ttak0422.nagi.mirror.json` の 2 ファイルを取り除きます。

- Chrome は `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`
- Edge は `~/Library/Application Support/Microsoft Edge/NativeMessagingHosts/`

## 映像と入力の扱い

どちらのモードも [ScreenCaptureKit のピッカー](https://developer.apple.com/videos/play/wwdc2023/10053/?time=344)で選んだ単一ウィンドウを共有します。画面全体の収録権限やアクセシビリティ権限は要求しません。音声の取得、映像のファイル保存、Neovim への映像転送も行いません。[ウィンドウの映像](https://developer.apple.com/videos/play/wwdc2022/10155/)を IOSurface 付きのサンプルバッファのまま AVFoundation に渡し、長辺を最大 2,560 ピクセル、更新を最大 30 fps に抑えます。

元のウィンドウは実際に開いたままです。Nagi を動かすと背面のブラウザが見える場合があります。最小化すると更新が止まります。画面外への移動、アプリ全体を隠す操作（⌘H）、保護されたコンテンツの表示は保証されません。

操作モードではユーザー専用の Unix ドメインソケットで中継プログラムと通信します。ブラウザのプロセスと移動前後のウィンドウ位置を照合してから、拡張機能が指定されたタブに Chrome DevTools Protocol（CDP）で接続します。入力内容は Nagi と中継プログラムを通ります。中継プログラムは内容を記録せず、外部から接続できるデバッグ用 TCP ポートも開きません。

## 開発時の確認

`NAGI_TEST_WINDOW=hidden make check` で描画と入力、`sh browser/host/check.sh` で中継とウィンドウ照合、`node --test browser/worker.test.mjs` で拡張機能を検証できます。いずれも Chrome や Edge の起動は不要です。

macOS で Chrome for Testing を別途自動起動する場合は、起動のたびに使い捨ての `--user-data-dir` と `--use-mock-keychain` を併用してください。プロファイルを分けただけでは「Chrome Safe Storage」へのアクセスを求められる場合があります。検証では個人のログイン情報を使わず、キーチェーンへのアクセスも許可しないでください。
