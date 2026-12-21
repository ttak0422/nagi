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

test:
	dotnet test --solution Nagi.slnx -c Release

check: test
	@tmp=$$(mktemp -d)
	trap 'rm -rf "$$tmp"' EXIT
	export NAGI_CASE="$$tmp/日本語 test.txt"
	printf 'test\n' > "$$NAGI_CASE"
	export NAGI_NVIM="$$tmp/nvim"
	printf '%s\n' '#!/bin/sh' 'export NAGI_WRAPPED=1' 'exec "$${NAGI_DEFAULT_NVIM:-nvim}" "$$@"' > "$$NAGI_NVIM"
	chmod +x "$$NAGI_NVIM"
	mkdir "$$tmp/zsh"
	printf '%s\n' 'printf "login startup output\n"' \
	  'export NAGI_TEST_PROFILE=loaded' > "$$tmp/zsh/.zprofile"
	ZDOTDIR="$$tmp/zsh" SHELL=/bin/zsh NAGI_LOGIN_SHELL=1 NAGI_EXPECT_PROFILE=1 \
	  nix run . -- -n -i NONE -u tests/Nagi.IntegrationTests/check-startup.lua "$$NAGI_CASE"
endif
