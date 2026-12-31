#!/bin/sh
# mural plugin instrument.flow [folder]: builds an instrument written in Flow as CLAP, VST3 and Audio
# Unit. Without a folder they go to ~/Library/Audio/Plug-Ins, where hosts look. The file defines the
# functions in native/plug/plug.h.
#
# MURAL_SIGN names the certificate, as for `mural app`.
set -e
here=$1; flow_root=$2; file=$3; folder=$4
[ -n "$file" ] || { echo 'usage: mural plugin instrument.flow [folder]' >&2; exit 2; }
[ "$(uname)" = Darwin ] || { echo "mural: plugin builds on a Mac" >&2; exit 1; }
[ -f "$file" ] || { echo "mural: no file $file" >&2; exit 1; }
if [ -n "$folder" ]; then
    mkdir -p "$folder"; clap=$folder; vst3=$folder; au=$folder
else
    all=$HOME/Library/Audio/Plug-Ins; clap=$all/CLAP; vst3=$all/VST3; au=$all/Components
    mkdir -p "$clap" "$vst3" "$au"
fi

work=$(mktemp -d)
work=$(cd -P "$work" && pwd)
dir=$(cd -P "$(dirname "$file")" && pwd)
name=$(basename "$file" .flow)
wrap=$dir/.mural_plugin_$name.flow
trap 'rm -rf "$work" "$wrap"' EXIT

# ---- Flow to C, and one object for each source ----
cat >"$wrap" <<WRAP
import "$name.flow"
import mural.embed { Embedded }

@flow_api
function mural_plugin() -> i32 {
    return 1
}
WRAP
(cd "$flow_root" && ./flow tool compiler/scripts/flowc_emit.flow --library --export mural_plugin "$wrap" "$work/plugin.c") >"$work/log" 2>&1 || { cat "$work/log" >&2; exit 1; }
rm -f "$wrap"
cc="cc -O2 -w -fPIC -fvisibility=hidden -mmacosx-version-min=13.0"
pids=
start() { "$@" & pids="$pids $!"; }
finish() { for p in $pids; do wait "$p" || { echo "mural: could not compile $file" >&2; exit 1; }; done; pids=; }
mkdir "$work/o"
start $cc -c -o "$work/o/plugin.o" "$work/plugin.c"
for f in mural_native.c mural_shaders.c mural_fx_shaders.c mural_thread.c mural_gpu.m mural_gpu_fx.m; do
    start $cc -c -o "$work/o/$f.o" "$here/native/$f"
done
finish

libs="-framework CoreMIDI -framework Carbon -framework CoreFoundation -framework Foundation -framework Metal -framework QuartzCore -framework Cocoa -framework AudioToolbox -framework CoreAudio"

# ---- what the plugin says about itself ----
cat >"$work/ask.c" <<'ASK'
#include <stdio.h>
#include "plug.h"
int main(void) {
    for (int i = 0; i < 8; i++) puts(plug_info(i));
    printf("%d\n", plug_param_count());
    return 0;
}
ASK
$cc -I"$here/native/plug" -o "$work/ask" "$work/ask.c" "$work"/o/*.o $libs
"$work/ask" >"$work/said"
line() { sed -n "$1p" "$work/said"; }
id=$(line 1); title=$(line 2); maker=$(line 3); version=$(line 4); code=$(line 5); makercode=$(line 6); about=$(line 7); count=$(line 9)
side=0; expression=0
for word in $(line 8); do
    case $word in side) side=1 ;; expression) expression=1 ;; esac
done
[ ${#code} = 4 ] && [ ${#makercode} = 4 ] || { echo "mural: the two codes in plug_info need four letters each" >&2; exit 1; }
case "$title$maker$about" in *[\<\>\&\"\\/]*) echo 'mural: the names in plug_info cannot hold < > & " \ or /' >&2; exit 1 ;; esac
class=$(printf %s "$id" | tr -c 'A-Za-z0-9' '_')
number=$(echo "$version" | awk -F. '{ print $1 * 65536 + $2 * 256 + $3 }')

cat >"$work/config.h" <<CONFIG
#define CPLUG_COMPANY_NAME "$maker"
#define CPLUG_COMPANY_EMAIL ""
#define CPLUG_PLUGIN_NAME "$title"
#define CPLUG_PLUGIN_URI ""
#define CPLUG_PLUGIN_VERSION "$version"
#define CPLUG_IS_INSTRUMENT 1
#ifndef CPLUG_NUM_INPUT_BUSSES
#define CPLUG_NUM_INPUT_BUSSES $side
#endif
#define CPLUG_NUM_OUTPUT_BUSSES 1
#define CPLUG_WANT_MIDI_INPUT 1
#define CPLUG_WANT_MIDI_OUTPUT 0
#define CPLUG_WANT_GUI 1
#define CPLUG_GUI_RESIZABLE 1
#define CPLUG_NUM_PARAMS $count
#define CPLUG_EVENT_FRAME_QUANTIZE 1
#define CPLUG_EVENT_QUEUE_SIZE 1024
#define CPLUG_WANT_NOTE_EXPRESSION $expression
#define CPLUG_VST3_CATEGORIES "Instrument|Synth"
#define CPLUG_VST3_TUID_COMPONENT '$code', 'comp', '$makercode', 0
#define CPLUG_VST3_TUID_CONTROLLER '$code', 'edit', '$makercode', 0
#define CPLUG_CLAP_ID "$id"
#define CPLUG_CLAP_DESCRIPTION "$about"
#define CPLUG_CLAP_FEATURES CLAP_PLUGIN_FEATURE_INSTRUMENT, CLAP_PLUGIN_FEATURE_SYNTHESIZER, CLAP_PLUGIN_FEATURE_STEREO
#define CPLUG_AUV2_BUNDLE_ID "$id.component"
#define CPLUG_AUV2_VERSION_INT $number
#define NDEBUG 1
#define kAudioUnitProperty_UserPlugin 0x6d75726c
CONFIG

sign=${MURAL_SIGN:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')}

# ---- one format: extension, cplug source, symbols the host looks for, bundle fields ----
build() {
    ext=$1; source=$2; symbols=$3; extra=$4; shift 4
    out=$work/$ext
    bundle=$out/$title.$ext
    mkdir -p "$bundle/Contents/MacOS"
    flags="-include $work/config.h -I$here/native/plug -I$here/native/plug/cplug -DMURAL_VIEW=MuralView_${class}_$ext"
    # Logic loads no instrument without an input, so an Audio Unit always has one.
    [ "$ext" != component ] || flags="$flags -DCPLUG_NUM_INPUT_BUSSES=1 -DCPLUG_AUV2_VIEW_CLASS=MuralFactory_$class -DCPLUG_AUV2_VIEW_CLASS_STR=\"MuralFactory_$class\""
    [ -z "$MURAL_PLUG_TEST" ] || flags="$flags -DMURAL_PLUG_TEST"
    $cc $flags -c -o "$out/plug.o" "$here/native/plug/plug.c"
    $cc $flags -fobjc-arc -c -o "$out/view.o" "$here/native/plug/view.m"
    $cc $flags -c -o "$out/format.o" "$here/native/plug/cplug/$source"
    [ -z "$MURAL_PLUG_TEST" ] || symbols="$symbols _mural_test_frames _mural_test_pointer _mural_test_picture"
    export=
    for s in $symbols; do export="$export -Wl,-exported_symbol,$s"; done
    $cc -bundle -Wl,-dead_strip $export -o "$bundle/Contents/MacOS/$title" "$work"/o/*.o "$out"/*.o $libs
    cat >"$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$title</string>
<key>CFBundleExecutable</key><string>$title</string>
<key>CFBundleIdentifier</key><string>$id.$ext</string>
<key>CFBundlePackageType</key><string>BNDL</string>
<key>CFBundleSignature</key><string>????</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
$extra
</dict></plist>
PLIST
    plutil -lint -s "$bundle/Contents/Info.plist"
    codesign --force --options runtime --sign "${sign:--}" "$bundle" 2>"$out/log" || { cat "$out/log" >&2; return 1; }
    codesign --verify --strict "$bundle"
}

component="<key>AudioComponents</key><array><dict>
<key>name</key><string>$maker: $title</string>
<key>description</key><string>$about</string>
<key>factoryFunction</key><string>GetPluginFactory</string>
<key>type</key><string>aumu</string>
<key>subtype</key><string>$code</string>
<key>manufacturer</key><string>$makercode</string>
<key>sandboxSafe</key><true/>
<key>version</key><integer>$number</integer>
</dict></array>"
start build clap cplug_clap.c _clap_entry ""
start build vst3 cplug_vst3.c "_GetPluginFactory _bundleEntry _bundleExit" ""
start build component cplug_auv2.c _GetPluginFactory "$component"
finish

# ---- put in place. Another maker's plugin of the same name stays. ----
place() {
    to=$2/$title.$1
    if [ -e "$to" ]; then
        there=$(plutil -extract CFBundleIdentifier raw "$to/Contents/Info.plist" 2>/dev/null || true)
        [ "$there" = "$id.$1" ] || { echo "mural: $to is another plugin ($there)" >&2; exit 1; }
        rm -rf "$to"
    fi
    ditto "$work/$1/$title.$1" "$to"
    echo "$to"
}
place clap "$clap"
place vst3 "$vst3"
place component "$au"
