#!/bin/sh
# Builds two examples as libraries, loads them from C and checks the picture, the controls and the sound.
set -e
root=$(cd -P "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$root/bin/mural" embed "$root/examples/rings.flow" "$tmp/rings.dylib" >"$tmp/build.log" 2>&1 || { cat "$tmp/build.log"; exit 1; }
"$root/bin/mural" embed "$root/examples/listen.flow" "$tmp/listen.dylib" >"$tmp/build.log" 2>&1 || { cat "$tmp/build.log"; exit 1; }
cc -O1 -o "$tmp/host_test" "$root/tests/host/host_test.c" -lm
"$tmp/host_test" "$tmp/rings.dylib" "${1:-}" "$tmp/listen.dylib"
