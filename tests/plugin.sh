#!/bin/sh
# Builds examples/outline as a plugin, plays it in a small host (tests/plugin/host_test.m), and runs
# the validators that are installed: clap-validator, and pluginval if PLUGINVAL names a copy that
# stays in the background. The Audio Unit has to be installed before auval finds it, so that check
# is `auval -v aumu Outl Murl` after `bin/mural plugin examples/outline/plugin.flow`.
set -e
here=$(cd -P "$(dirname "$0")/.." && pwd)
[ "$(uname)" = Darwin ] || { echo "plugin.sh: needs a Mac, skipped"; exit 0; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
MURAL_PLUG_TEST=1 "$here/bin/mural" plugin "$here/examples/outline/plugin.flow" "$work/test" >"$work/log" 2>&1 || { cat "$work/log"; exit 1; }
cc -O1 -w -fobjc-arc -I"$here/native/plug/cplug" -o "$work/host_test" "$here/tests/plugin/host_test.m" -framework Cocoa
cc -O1 -w -fobjc-arc -I"$here/native/plug/cplug" -o "$work/views_test" "$here/tests/plugin/views_test.m" -framework Cocoa -framework AudioToolbox
"$work/host_test" "$work/test/Outline.clap" "$1"
"$work/views_test" "$work/test/Outline.vst3" "$work/test/Outline.component"
"$here/bin/mural" plugin "$here/examples/outline/plugin.flow" "$work/ship" >"$work/log" 2>&1 || { cat "$work/log"; exit 1; }
if command -v clap-validator >/dev/null; then
    clap-validator validate "$work/ship/Outline.clap" >"$work/log" 2>&1 || { cat "$work/log"; exit 1; }
    echo "clap-validator: $(grep 'tests run' "$work/log" | sed 's/.\[[0-9;]*m//g')"
fi
if [ -n "$PLUGINVAL" ]; then
    "$PLUGINVAL" --skip-gui-tests --strictness-level 10 --validate "$work/ship/Outline.vst3" >"$work/log" 2>&1 || { tail -40 "$work/log"; exit 1; }
    echo "pluginval: $(tail -1 "$work/log")"
fi
echo "plugin.sh: all checks passed"
