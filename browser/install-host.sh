#!/bin/sh
# Register the helper only for the browser the user selected.
set -eu
case "${1:-}" in
    chrome) browser="Google/Chrome" ;;
    edge) browser="Microsoft Edge" ;;
    *) echo "Usage: $0 chrome|edge" >&2; exit 2 ;;
esac
base="$HOME/Library/Application Support"
directory="$base/$browser/NativeMessagingHosts"
host=io.github.ttak0422.nagi.mirror
origin=chrome-extension://banblhplmkkcacboiaolabcgdnecefeh/
root=$(cd "$(dirname "$0")" && pwd)
umask 077
mkdir -p "$directory"
tmp=$(mktemp -d "$directory/.nagi.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
cc -std=gnu11 -O2 "$root/host/relay.c" -o "$tmp/$host"
/usr/bin/plutil -create xml1 "$tmp/manifest"
/usr/bin/plutil -insert name -string "$host" "$tmp/manifest"
/usr/bin/plutil -insert description -string 'Nagi window mirror' "$tmp/manifest"
/usr/bin/plutil -insert type -string stdio "$tmp/manifest"
/usr/bin/plutil -insert path -string "$directory/$host" "$tmp/manifest"
/usr/bin/plutil -insert allowed_origins -json "[\"$origin\"]" "$tmp/manifest"
mv "$tmp/$host" "$directory/$host"
/usr/bin/plutil -convert json "$tmp/manifest"
mv "$tmp/manifest" "$directory/$host.json"
printf 'Native host installed for %s. Load the unpacked extension from %s/extension\n' "$browser" "$root"
