#!/bin/sh
# mural app sketch.flow "Name" [folder]: builds a sketch as a macOS app and puts it in /Applications,
# or in the folder named. An icon.flow next to the sketch draws the icon, at 1024 by 1024.
#
# MURAL_SIGN names the certificate. Without it the first Developer ID on this Mac signs the app.
# With no certificate the signature is ad hoc, and macOS asks for the microphone after each build.
set -e
here=$1; flow_root=$2; sketch=$3; name=$4; folder=${5:-/Applications}
[ -n "$sketch" ] && [ -n "$name" ] || { echo 'usage: mural app sketch.flow "Name" [folder]' >&2; exit 2; }
[ "$(uname)" = Darwin ] || { echo "mural: app makes a macOS app and needs a Mac" >&2; exit 1; }
case $name in */*|*[\<\>\&]*) echo "mural: a name cannot hold / < > or &" >&2; exit 2 ;; esac

id=mural.$(printf %s "$name" | tr 'A-Z ' 'a-z-' | tr -cd 'a-z0-9-')
app=$folder/$name.app
if [ -e "$app" ]; then
    there=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)
    [ "$there" = "$id" ] || { echo "mural: $app is another app ($there)" >&2; exit 1; }
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
new=$work/$name.app
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"

# flow gfx builds and then runs. MURAL_BUILD_ONLY ends the run where the window would open. The
# link leaves out libraries that nothing uses. Flow's runtime uses OpenSSL from Homebrew, which a
# signed app may not load, so it goes into the program itself.
link="# +-Wl,-dead_strip +-Wl,-dead_strip_dylibs"
ssl=$(brew --prefix openssl@3 2>/dev/null || true)/lib
if [ -f "$ssl/libssl.a" ] && [ -f "$ssl/libcrypto.a" ]; then
    link="$link x-lssl x-lcrypto +$ssl/libssl.a +$ssl/libcrypto.a"
fi
MURAL_BUILD_ONLY=1 CCC_OVERRIDE_OPTIONS=$link flow gfx "$sketch" >"$work/log" 2>&1 || { cat "$work/log" >&2; exit 1; }
exe=$new/Contents/MacOS/$name
cp "$flow_root/build/$(basename "$sketch" .flow).gfx" "$exe"
outside=$(otool -L "$exe" | sed 1d | awk '{print $1}' | grep -vE '^(/System/|/usr/lib/)' || true)
[ -z "$outside" ] || { echo "mural: a signed app cannot load" $outside >&2; exit 1; }

icon=
drawing=$(dirname "$sketch")/icon.flow
if [ -f "$drawing" ]; then
    "$here/bin/mural" shot "$drawing" "$work/icon.ppm" 1
    set="$work/AppIcon.iconset"
    mkdir "$set"
    for n in 16 32 128 256 512; do
        sips -s format png -z $n $n "$work/icon.ppm" --out "$set/icon_${n}x$n.png" >/dev/null
        sips -s format png -z $((n * 2)) $((n * 2)) "$work/icon.ppm" --out "$set/icon_${n}x$n@2x.png" >/dev/null
    done
    iconutil -c icns -o "$new/Contents/Resources/AppIcon.icns" "$set"
    icon='<key>CFBundleIconFile</key><string>AppIcon</string>'
fi

cat > "$new/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>$name listens to the microphone while its voice input is on.</string>
$icon
</dict></plist>
PLIST
plutil -lint -s "$new/Contents/Info.plist"

cat > "$work/rights.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
PLIST
sign=${MURAL_SIGN:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')}
codesign --force --options runtime --entitlements "$work/rights.plist" --sign "${sign:--}" "$new" 2>"$work/log" || { cat "$work/log" >&2; exit 1; }
codesign --verify --strict "$new"

[ ! -e "$app" ] || rm -rf "$app"
ditto "$new" "$app"
echo "$app"
