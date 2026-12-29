# POC rules

During the proof of concept, do not change `README.md` unless the user explicitly asks you to update it.

## GUI の動作検証

通常は `make test` または `make check` で、ウィンドウを表示せずに実際の描画を検証する。
個別の自動検証で `make dev` などを使うときも、`NAGI_TEST_WINDOW=hidden` を指定し、検証後に Neovim が終了するようにする。
画面の見え方やフォーカス移動など、実際の表示が必要な場合は `make dev` や `NAGI_TEST_WINDOW=visible make check` で確認する。
