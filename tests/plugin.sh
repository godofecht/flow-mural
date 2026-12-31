#!/bin/sh
# Builds the plugins of examples/, plays each in a small host (tests/plugin), opens the editors of
# all three formats, and runs the validators that are installed: clap-validator, and pluginval if
# PLUGINVAL names a copy that stays in the background. auval finds an Audio Unit only when it is
# installed, so that check is `auval -v aumu Outl Murl` or `auval -v aumu KDia Murl` after
# `bin/mural plugin`.
#
# tests/plugin.sh [example] [picture.ppm] runs one, and keeps a picture of its editor.
set -e
here=$(cd -P "$(dirname "$0")/.." && pwd)
[ "$(uname)" = Darwin ] || { echo "plugin.sh: needs a Mac, skipped"; exit 0; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# ---- one plugin: example, name, editor width and height ----
check() {
    example=$1; name=$2; dir=$work/$1; file=$here/examples/$1/plugin.flow
    mkdir "$dir"
    MURAL_PLUG_TEST=1 "$here/bin/mural" plugin "$file" "$dir/test" >"$dir/log" 2>&1 || { cat "$dir/log"; return 1; }
    cc -O1 -w -fobjc-arc -I"$here/native/plug/cplug" -o "$dir/plays" "$here/tests/plugin/${example}_test.m" -framework Cocoa || return 1
    cc -O1 -w -fobjc-arc -I"$here/native/plug/cplug" -o "$dir/views" "$here/tests/plugin/views_test.m" -framework Cocoa -framework AudioToolbox || return 1
    cc -O1 -w -fobjc-arc -I"$here/native/plug/cplug" -o "$dir/notes" "$here/tests/plugin/notes_test.m" -framework Cocoa -framework AudioToolbox -framework CoreMIDI || return 1
    "$dir/plays" "$dir/test/$name.clap" "$5" || return 1
    "$dir/notes" "$dir/test/$name.vst3" "$dir/test/$name.component" || return 1
    "$dir/views" "$dir/test/$name.vst3" "$dir/test/$name.component" "$3" "$4" || return 1
    "$here/bin/mural" plugin "$file" "$dir/ship" >"$dir/log" 2>&1 || { cat "$dir/log"; return 1; }
    if command -v clap-validator >/dev/null; then
        clap-validator validate "$dir/ship/$name.clap" >"$dir/log" 2>&1 || { cat "$dir/log"; return 1; }
        echo "clap-validator: $(grep 'tests run' "$dir/log" | sed 's/.\[[0-9;]*m//g')"
    fi
    if [ -n "$PLUGINVAL" ]; then
        "$PLUGINVAL" --skip-gui-tests --strictness-level 10 --validate "$dir/ship/$name.vst3" >"$dir/log" 2>&1 || { tail -40 "$dir/log"; return 1; }
        echo "pluginval: $(tail -1 "$dir/log")"
    fi
    echo "$name: all checks passed"
}

pids=
[ -n "$1" ] && [ "$1" != outline ] || { check outline Outline 896 576 "$2" >"$work/a" 2>&1 & pids="$pids $!"; }
[ -n "$1" ] && [ "$1" != kdial ] || { check kdial K-Dial 864 700 "$2" >"$work/b" 2>&1 & pids="$pids $!"; }
[ -n "$pids" ] || { echo "plugin.sh: no plugin $1" >&2; exit 2; }
bad=0
for p in $pids; do wait "$p" || bad=1; done
cat "$work"/[ab]
[ $bad = 0 ] || { echo "plugin.sh: FAILED"; exit 1; }
echo "plugin.sh: all checks passed"
