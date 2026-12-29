# POC rules

During the proof of concept, do not change `README.md` unless the user explicitly asks you to update it.

## GUI testing

Use `make test` or `make check` to verify actual rendering. Both commands keep the window hidden by default.
For individual automated checks with `make dev` or a similar command, set `NAGI_TEST_WINDOW=hidden`.
Make sure Neovim exits when the check finishes.

If you need a visible window to check appearance or focus changes, run `make dev` or `NAGI_TEST_WINDOW=visible make check`.
