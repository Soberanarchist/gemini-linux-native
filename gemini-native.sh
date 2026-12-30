#!/bin/bash
# Starts Gemini from the folder this script is in, wherever that is.
cd "$(dirname "$(readlink -f "$0")")" || exit 1
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

for f in runtime/electron app; do
    [ -e "$f" ] || { echo "$PWD/$f is missing. See \"Setup\" in README.md." >&2; exit 1; }
done

# Chromium's sandbox needs user namespaces, or its helper owned by root with the setuid bit.
# It's only switched off if this computer has neither.
sandbox=()
if ! unshare -Urpn --fork true 2>/dev/null &&
   ! [ "$(stat -c '%u %a' runtime/chrome-sandbox 2>/dev/null)" = "0 4755" ]; then
    echo "Starting without Chromium's sandbox. See \"Known limitations\" in README.md." >&2
    sandbox=(--no-sandbox)
fi

exec ./runtime/electron app "${sandbox[@]}" "$@"
