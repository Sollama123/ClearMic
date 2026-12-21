#!/bin/bash
# Builds everything: Swift package (DSP + core + CLI; unit tests are separate — see
# Scripts/test.sh), the virtual microphone driver, and the SwiftUI app bundle.
#
#   usage: Scripts/build.sh [--release]
# Output:
#   build/DerivedData/Build/Products/<Debug|Release>/ClearMic.app
#   build/Driver/ClearMicVirtualMic.driver
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="Debug"
for arg in "$@"; do
  case "$arg" in
    --release|-r) CONFIG="Release" ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

echo "==> Swift package ($CONFIG)"
swift build -c "$(echo "$CONFIG" | tr '[:upper:]' '[:lower:]')"

echo "==> Virtual microphone driver"
bash Scripts/build-driver.sh

echo "==> Xcode project (XcodeGen)"
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required to build the app bundle. Install it with: brew install xcodegen" >&2
  exit 1
fi
xcodegen generate >/dev/null

echo "==> ClearMic.app ($CONFIG)"
BUILD_LOG="$(mktemp)"
trap 'rm -f "$BUILD_LOG"' EXIT
set +e
xcodebuild -project ClearMic.xcodeproj -scheme ClearMic -configuration "$CONFIG" \
  -derivedDataPath build/DerivedData build >"$BUILD_LOG" 2>&1
XCODE_STATUS=$?
set -e
grep -E "error:|warning: .*ClearMicApp|BUILD (SUCCEEDED|FAILED)" "$BUILD_LOG" || true
if [[ "$XCODE_STATUS" -ne 0 ]]; then
  echo "xcodebuild failed (exit $XCODE_STATUS). Last 30 lines:" >&2
  tail -n 30 "$BUILD_LOG" >&2
  exit "$XCODE_STATUS"
fi

APP="build/DerivedData/Build/Products/$CONFIG/ClearMic.app"
if [[ ! -d "$APP" ]]; then
  echo "Build failed: $APP not found" >&2
  exit 1
fi

# Embed ClearMic's own virtual microphone driver so the app can install it with one click
# (the dashboard button / first-launch admin prompt). Re-sign ad-hoc because the bundle changed.
DRIVER="build/Driver/ClearMicVirtualMic.driver"
if [[ -d "$DRIVER" ]]; then
  rm -rf "$APP/Contents/Resources/ClearMicVirtualMic.driver"
  mkdir -p "$APP/Contents/Resources"
  ditto "$DRIVER" "$APP/Contents/Resources/ClearMicVirtualMic.driver"
  codesign --force --deep --sign - --options runtime --entitlements App/ClearMic.entitlements "$APP" >/dev/null
  echo "==> Embedded virtual microphone driver in $APP/Contents/Resources"
fi
echo "==> Built $APP"
