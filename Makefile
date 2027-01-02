.PHONY: dev test check

# The Nix shell provides GNU Make, the SDK and the locked NuGet feed.
ifeq ($(if $(RestoreSources),$(filter oneshell,$(.FEATURES))),)
dev test check:
	@nix develop . -c make $@
else
.ONESHELL:
SHELL := /bin/zsh
.SHELLFLAGS := -eu -c

# Skip MSBuild only when both inputs and the complete Debug output match.
dev:
	@setopt extendedglob
	project=src/Nagi
	cache=$$project/obj/nagi-dev
	target=''
	if [[ -f $$cache ]]; then read -r target < "$$cache" || target=''; fi
	inputs=$$(sha256sum Makefile global.json Directory.Build.* Directory.Packages.props \
	  "$$project"/*(.N) "$$project"/^(bin|obj)/**/*(.N))
	snapshot() {
	  print -r -- "$$target"
	  print -r -- "$${commands[dotnet]} $${commands[clang]} $$RestoreSources"
	  print -r -- "$$inputs"
	  sha256sum "$${target:h}"/**/*(.N)
	}
	if [[ $$target != "$$PWD/$$project/bin/Debug/"* || ! -f $$target || "$$(snapshot)" != "$$(<"$$cache")" ]]; then
	  target=$$(dotnet build "$$project" -c Debug -t:Build -getProperty:TargetPath) || {
	    print -u2 -r -- "$$target"
	    exit 1
	  }
	  [[ -f $$target ]] || { print -u2 -r -- "Missing Debug output: $$target"; exit 1; }
	  snapshot > "$$cache.$$$$"
	  mv "$$cache.$$$$" "$$cache"
	fi
	exec dotnet "$$target" $(ARGS)

# NAGI_TEST_WINDOW=visible restores the on-screen tests for visual inspection.
test:
	dotnet test --solution Nagi.slnx -c Release

check: test
	@tmp=$$(mktemp -d)
	trap 'rm -rf "$$tmp"' EXIT
	pkg=$$(nix build . --no-link --print-out-paths)
	export NAGI_TEST_WINDOW="$${NAGI_TEST_WINDOW:-hidden}"
	export NAGI_CASE="$$tmp/日本語 test.txt"
	printf 'test\n' > "$$NAGI_CASE"
	mkdir -p "$$tmp/zsh" "$$tmp/.config/nagi"
	printf '%s\n' '[markdown]' 'optimize_size = true' \
	  '[markdown.mermaid]' 'css = "text.pele-label { font-size: 12.5px; }"' > "$$tmp/.config/nagi/config.toml"
	printf '%s\n' '#!/bin/sh' 'export NAGI_WRAPPED=1' 'exec "$${NAGI_DEFAULT_NVIM:?}" "$$@"' > "$$tmp/zsh/nvim"
	chmod +x "$$tmp/zsh/nvim"
	printf '%s\n' 'export ZDOTDIR="$$ZDOTDIR/zsh"' > "$$tmp/.zshenv"
	printf '%s\n' 'echo "login startup output"' 'echo login >> "$$ZDOTDIR/log"' \
	  'export NAGI_NVIM="$$ZDOTDIR/nvim"' > "$$tmp/zsh/.zprofile"
	printf '%s\n' 'exit 1' > "$$tmp/zsh/.zshrc"
	SHELL=/bin/zsh ZDOTDIR="$$tmp" XDG_CONFIG_HOME="$$tmp/.config" NAGI_NVIM="$$tmp/zsh/nvim" \
	  "$$pkg/bin/nagi" -n -i NONE -u tests/Nagi.IntegrationTests/check-startup.lua "$$NAGI_CASE"
	test ! -e "$$tmp/zsh/log"

	# Launch Services does not report the app's exit status. Check what Neovim saw.
	/usr/bin/open -ngW --env HOME="$$tmp" --env CFFIXED_USER_HOME="$$tmp" --env XDG_CONFIG_HOME="$$tmp/.config" \
	  --env NAGI_TEST_WINDOW="$$NAGI_TEST_WINDOW" \
	  --env SHELL=zsh --env ZDOTDIR="$$tmp" --env NAGI_NVIM=/usr/bin/false \
	  "$$pkg/Applications/Nagi.app" --args --clean -n -i NONE \
	  -c 'call writefile([$$NAGI_WRAPPED], $$HOME .. "/wrapped")' \
	  -c 'lua vim.defer_fn(function() vim.cmd("qa!") end, 100)'
	test "$$(<"$$tmp/zsh/log")" = login
	test "$$(<"$$tmp/wrapped")" = 1

	# nix-darwin copies the app out of the store. Its launcher must find
	# the bundled executable even when Spotlight starts it from /.
	app="$$tmp/Nix Apps/Nagi.app"
	mkdir -p "$${app:h}"
	cp -R "$$pkg/Applications/Nagi.app" "$$app"
	chmod -R u+w "$$app"
	printf '%s\n' 'export ZDOTDIR=zsh' > "$$tmp/.zshenv"
	printf '%s\n' 'export PATH="$$HOME/$$ZDOTDIR:$$PATH"' 'export NAGI_NVIM=nvim' \
	  'export NAGI_PROFILE=loaded' > "$$tmp/zsh/.zprofile"
	/usr/bin/env -i /usr/bin/open -ngW --env HOME="$$tmp" --env CFFIXED_USER_HOME="$$tmp" \
	  --env NAGI_TEST_WINDOW="$$NAGI_TEST_WINDOW" \
	  "$$app" --args --clean -n -i NONE \
	  -c 'call writefile([$$NAGI_RUNTIME], $$HOME .. "/runtime")' \
	  -c 'call writefile([$$NAGI_PROFILE, $$NAGI_WRAPPED, expand("%:t")], $$HOME .. "/profile")' \
	  -c 'lua vim.defer_fn(function() vim.cmd("qa!") end, 100)' "$$NAGI_CASE"
	test "$$(<"$$tmp/profile")" = "$$(printf '%s\n' loaded 1 "$${NAGI_CASE:t}")"
	[[ "$$(<"$$tmp/runtime")" -ef "$$app/Contents/MacOS/Runtime" ]]
endif
