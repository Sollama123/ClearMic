#!/bin/bash
# Builds a Release app, the virtual microphone driver, and a distributable folder/ZIP/DMG:
#   dist/ClearMic-<version>/
#     ClearMic.app
#     driver/ClearMicVirtualMic.driver
#     Install Virtual Mic.command     (double-click; asks for admin password once)
#     Uninstall Virtual Mic.command
#     README.md, LICENSE, THIRD_PARTY_NOTICES.md
#   dist/ClearMic-<version>.zip
#   dist/ClearMic-<version>.dmg         (if hdiutil is available)
# Everything is ad-hoc signed: this is a local beta build, not notarized. See docs/TESTING.md.
#
#   usage: Scripts/package.sh [--no-dmg]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

bash Scripts/check-version.sh

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' App/Info.plist)"
APP="build/DerivedData/Build/Products/Release/ClearMic.app"
DIST="$ROOT/dist/ClearMic-$VERSION"

bash Scripts/build.sh --release
if [[ ! -d "$APP" ]]; then
  echo "Release app not found at $APP" >&2
  exit 1
fi
if [[ ! -d "build/Driver/ClearMicVirtualMic.driver" ]]; then
  echo "Driver not found at build/Driver/ClearMicVirtualMic.driver" >&2
  exit 1
fi

rm -rf "$DIST"
mkdir -p "$DIST/driver"
ditto "$APP" "$DIST/ClearMic.app"
ditto "build/Driver/ClearMicVirtualMic.driver" "$DIST/driver/ClearMicVirtualMic.driver"
cp LICENSE "$DIST/LICENSE"
[[ -f docs/THIRD_PARTY_NOTICES.md ]] && cp docs/THIRD_PARTY_NOTICES.md "$DIST/THIRD_PARTY_NOTICES.md"
[[ -f docs/VIRTUAL_MIC.md ]] && cp docs/VIRTUAL_MIC.md "$DIST/VIRTUAL_MIC.md"

cat > "$DIST/Install Virtual Mic.command" <<'CMD'
#!/bin/bash
# Installs ClearMic's virtual microphone driver (one-time; asks for your admin password).
# The driver ships inside this folder — nothing is downloaded.
set -euo pipefail
cd "$(dirname "$0")"
SRC="driver/ClearMicVirtualMic.driver"
DEST="/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver"
if [[ ! -d "$SRC" ]]; then
  echo "driver/ClearMicVirtualMic.driver is missing from this folder." >&2
  read -r -p "Press Return to close." _; exit 1
fi
echo "ClearMic Virtual Mic — one-time installer"
echo "This copies the driver into /Library/Audio/Plug-Ins/HAL (admin password required) and"
echo "restarts coreaudiod so macOS registers the new audio device."
read -r -p "Continue? [y/N] " answer
case "${answer:-}" in
  y|Y|yes|YES) ;;
  *) echo "Cancelled. Nothing was changed."; read -r -p "Press Return to close." _; exit 1 ;;
esac
if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then SUDO=""; else SUDO="sudo"; fi
$SUDO mkdir -p "/Library/Audio/Plug-Ins/HAL"
$SUDO rm -rf "$DEST"
$SUDO cp -R "$SRC" "$DEST"
$SUDO chown -R root:wheel "$DEST"
$SUDO chmod -R go-w "$DEST"
$SUDO killall coreaudiod 2>/dev/null || true
sleep 2
echo
echo "Installed. Open ClearMic and press Check Again; “ClearMic Virtual Mic”"
echo "will appear in the microphone list of your call apps."
read -r -p "Press Return to close." _
CMD
chmod +x "$DIST/Install Virtual Mic.command"

cat > "$DIST/Uninstall Virtual Mic.command" <<'CMD'
#!/bin/bash
# Removes ClearMic's virtual microphone driver. BlackHole (if installed) is left untouched.
set -euo pipefail
DEST="/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver"
if [[ ! -d "$DEST" ]]; then echo "ClearMic Virtual Mic is not installed — nothing to remove."; read -r -p "Press Return to close." _; exit 0; fi
read -r -p "Remove $DEST and restart coreaudiod? [y/N] " answer
case "${answer:-}" in
  y|Y|yes|YES) ;;
  *) echo "Cancelled. Nothing was changed."; read -r -p "Press Return to close." _; exit 1 ;;
esac
if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then SUDO=""; else SUDO="sudo"; fi
$SUDO rm -rf "$DEST"
$SUDO killall coreaudiod 2>/dev/null || true
echo "Removed."
read -r -p "Press Return to close." _
CMD
chmod +x "$DIST/Uninstall Virtual Mic.command"

# README shipped inside the archive
if [[ -f README.md ]]; then cp README.md "$DIST/README.md"; fi

# ---- ZIP --------------------------------------------------------------------------------------
( cd "$ROOT/dist" && rm -f "ClearMic-$VERSION.zip" && ditto -c -k --keepParent "ClearMic-$VERSION" "ClearMic-$VERSION.zip" )
echo "ZIP: $ROOT/dist/ClearMic-$VERSION.zip"

# ---- DMG (optional) ---------------------------------------------------------------------------
if [[ "${1:-}" != "--no-dmg" ]] && command -v hdiutil >/dev/null 2>&1; then
  STAGE="$(mktemp -d)/ClearMic $VERSION"
  mkdir -p "$STAGE"
  ditto "$DIST/ClearMic.app" "$STAGE/ClearMic.app"
  ln -s /Applications "$STAGE/Applications"
  mkdir -p "$STAGE/Virtual Mic Driver"
  ditto "$DIST/driver/ClearMicVirtualMic.driver" "$STAGE/Virtual Mic Driver/ClearMicVirtualMic.driver"
  cp "$DIST/Install Virtual Mic.command" "$STAGE/Virtual Mic Driver/Install Virtual Mic.command"
  cp "$DIST/Uninstall Virtual Mic.command" "$STAGE/Virtual Mic Driver/Uninstall Virtual Mic.command"
  rm -f "$ROOT/dist/ClearMic-$VERSION.dmg"
  if hdiutil create -volname "ClearMic $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$ROOT/dist/ClearMic-$VERSION.dmg" >/dev/null; then
    echo "DMG: $ROOT/dist/ClearMic-$VERSION.dmg"
  else
    echo "DMG creation failed (non-fatal); the ZIP is available."
  fi
  rm -rf "$(dirname "$STAGE")"
fi

echo
echo "== Checksums"
(
  cd "$ROOT/dist"
  FILES=("ClearMic-$VERSION.zip")
  [[ -f "ClearMic-$VERSION.dmg" ]] && FILES+=("ClearMic-$VERSION.dmg")
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${FILES[@]}" | tee "SHA256SUMS.txt"
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${FILES[@]}" | tee "SHA256SUMS.txt"
  fi
)
echo
echo "Note: ad-hoc signed, not notarized. On another Mac the first launch needs"
echo "System Settings > Privacy & Security > 'Open Anyway' (or right-click > Open)."
