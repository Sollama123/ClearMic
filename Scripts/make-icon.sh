#!/bin/bash
# Regenerates the ClearMic app icon from Scripts/make_icon.swift:
#   Resources/AppIcon/ClearMic-1024.png   master artwork
#   Resources/AppIcon/ClearMic.icns       .icns for packaging / Finder
#   Resources/Assets.xcassets/AppIcon.appiconset/*.png  asset catalog used by the app
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$PWD"
OUT="$ROOT/Resources/AppIcon"
ASSETS="$ROOT/Resources/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$OUT" "$ASSETS"

MASTER="$OUT/ClearMic-1024.png"
swift "$ROOT/Scripts/make_icon.swift" "$MASTER"

TMP_ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$TMP_ICONSET"

emit() { # name size
  sips -z "$2" "$2" "$MASTER" --out "$1" >/dev/null
}
emit "$TMP_ICONSET/icon_16x16.png" 16
emit "$TMP_ICONSET/icon_16x16@2x.png" 32
emit "$TMP_ICONSET/icon_32x32.png" 32
emit "$TMP_ICONSET/icon_32x32@2x.png" 64
emit "$TMP_ICONSET/icon_128x128.png" 128
emit "$TMP_ICONSET/icon_128x128@2x.png" 256
emit "$TMP_ICONSET/icon_256x256.png" 256
emit "$TMP_ICONSET/icon_256x256@2x.png" 512
emit "$TMP_ICONSET/icon_512x512.png" 512
cp "$MASTER" "$TMP_ICONSET/icon_512x512@2x.png"

iconutil -c icns "$TMP_ICONSET" -o "$OUT/ClearMic.icns"

cp "$TMP_ICONSET/"*.png "$ASSETS/"

cat > "$ASSETS/Contents.json" <<'JSON'
{
  "images" : [
    { "idiom" : "mac", "scale" : "1x", "size" : "16x16", "filename" : "icon_16x16.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "16x16", "filename" : "icon_16x16@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "32x32", "filename" : "icon_32x32.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "32x32", "filename" : "icon_32x32@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "128x128", "filename" : "icon_128x128.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "128x128", "filename" : "icon_128x128@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "256x256", "filename" : "icon_256x256.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "256x256", "filename" : "icon_256x256@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "512x512", "filename" : "icon_512x512.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "512x512", "filename" : "icon_512x512@2x.png" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON

cat > "$ROOT/Resources/Assets.xcassets/Contents.json" <<'JSON'
{ "info" : { "author" : "xcode", "version" : 1 } }
JSON

rm -rf "$(dirname "$TMP_ICONSET")"
echo "Icon regenerated: $MASTER, $OUT/ClearMic.icns, $ASSETS"
