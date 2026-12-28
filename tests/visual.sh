#!/bin/sh
# Turns every shader in shaders/ into a Kahlo pack and YUI shaders, then checks them:
# the source compiles under `flow shader`, YUI lints and draws each one, Kahlo compiles and draws each one.
set -e
root=$(cd -P "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
yui=${YUP_YUI_TOOL:-$HOME/yup-main/build-tool/yup_yui_tool}
fail=0

for shader in "$root"/shaders/*.flow; do
    name=$(basename "$shader" .flow)
    flow shader "$shader" --emit-only >"$tmp/log" 2>&1 && grep -q "Metal:" "$tmp/log" || { echo "FAILED: $name compiles under flow shader"; cat "$tmp/log"; fail=1; }
    "$root/bin/mural" visual "$shader" "$tmp/out" >"$tmp/log" 2>&1 || { echo "FAILED: $name translates"; cat "$tmp/log"; fail=1; continue; }
    if [ -x "$yui" ]; then
        upper=$(grep ' inputs$' "$tmp/log" | tail -1 | cut -d: -f1)
        printf 'import "%s.yui";\n\ndrawing Fill {\n    use %s { bounds: bounds; }\n}\n\nComponent { drawing: Fill; preferredWidth: 160; preferredHeight: 100; }\n' "$name" "$upper" > "$tmp/out/yui/page_$name.yui"
        "$yui" lint --strict "$tmp/out/yui/page_$name.yui" >"$tmp/log" 2>&1 && [ ! -s "$tmp/log" ] || { echo "FAILED: $name lints in YUI"; cat "$tmp/log"; fail=1; }
        "$yui" render "$tmp/out/yui/page_$name.yui" --output "$tmp/$name.png" --size 160x100 --scale 1 >"$tmp/log" 2>&1 || { echo "FAILED: $name draws in YUI"; cat "$tmp/log"; fail=1; }
        python3 "$root/tests/colors.py" "$tmp/$name.png" 8 || { echo "FAILED: $name draws a picture in YUI"; fail=1; }
    fi
done
[ -x "$yui" ] || echo "visual.sh: no YUI tool at $yui, YUI checks skipped"

"$root/bin/mural" pack mural.shaders "Flow shaders" "$tmp/pack" "$root"/shaders/*.flow >"$tmp/log" 2>&1 || { echo "FAILED: the pack builds"; cat "$tmp/log"; fail=1; }
python3 "$root/tests/kahlo.py" "$tmp/pack" || fail=1

[ $fail = 0 ] && echo "visual.sh: all checks passed"
exit $fail
