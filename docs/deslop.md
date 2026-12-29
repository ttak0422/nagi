# コード構造のチェック

リポジトリのルートで次のコマンドを実行します。検査は任意です。
初回は Nix が固定版の [deslop-please](https://github.com/deterministic-machines/deslop-please) を取得してビルドします。

```sh
./scripts/deslop
./scripts/deslop --all
```

通常は新しい指摘を表示します。`--all` を付けると、
`.deslop-please.allow` に記録した既存の指摘も確認できます。
指摘を解消したら、対応する行をこの一覧から削除してください。

JavaScript は構文を解析します。C#、Objective-C、C、ヘッダー、Metal、Lua、Nix は、
それぞれのファイルの行数とパスをまとめて検査します。
この検査で分かるのは、2,000 行を超えるファイルと直下の項目が 15 個を超えるディレクトリです。
C# や Objective-C の依存関係は解析できません。
