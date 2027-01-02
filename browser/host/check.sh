#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d ./probe.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
cc -std=gnu11 -O2 -Wall -Wextra -Werror relay.c -o "$tmp/relay"
cc -std=gnu11 -O2 -Wall -Wextra -Werror -fobjc-arc -framework AppKit test.m \
    ../../src/Nagi/Platform/macOS/MirrorPort.m ../../src/Nagi/Platform/macOS/MirrorControl.m -o "$tmp/test"
NAGI_TEST_WINDOW=hidden "$tmp/test" "$PWD/$tmp/relay"
