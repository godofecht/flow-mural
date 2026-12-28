#!/bin/sh
# Builds the YUP bridge against a YUP checkout and runs it on a real YUI document.
# YUP_FLOW names a yup_flow folder with a built libyup_yui_flow.a. The default is ~/yup_flow.
set -e
root=$(cd -P "$(dirname "$0")/.." && pwd)
yup=${YUP_FLOW:-$HOME/yup_flow}
[ -f "$yup/build/libyup_yui_flow.a" ] || { echo "yup.sh: no YUP build at $yup, skipped"; exit 0; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$root/bin/mural" embed "$root/examples/rings.flow" "$tmp/rings.dylib" >"$tmp/build.log" 2>&1 || { cat "$tmp/build.log"; exit 1; }
defs=$(sed -n 's/^  "\(-D[^"]*\)",$/\1/p' "$yup/examples/focus/flow.toml")
frameworks=$(sed -n '/^frameworks/,/^]/s/^  "\([^"]*\)",$/-framework \1/p' "$yup/examples/focus/flow.toml")
c++ -std=c++20 -O1 -w $defs \
    -I"$yup/upstream/modules" -I"$yup/upstream/thirdparty" \
    -I"$yup/upstream/thirdparty/rive/include" -I"$yup/upstream/thirdparty/rive/source" \
    -I"$yup/build/_yup_shader_bundles" -I"$yup/build/externals/xsimd/include" \
    -I"$yup/build/externals/lzav_library" -I"$yup/build/externals/xxhash_library/include" \
    -I"$yup/build/externals/SDL3/include" \
    -o "$tmp/yui_test" "$root/tests/yup/yui_test.cpp" \
    "$yup/build/libyup_yui_flow.a" "$yup/build/_deps/sdl3-build/libSDL3.a" $frameworks
"$tmp/yui_test" "$tmp/rings.dylib"
