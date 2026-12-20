#!/bin/bash
# One-time setup for a fresh checkout: checks the toolchain, regenerates the icon if missing,
# generates the Xcode project and resolves the Swift package. Builds nothing installable and
# installs no drivers.
#
#   usage: Scripts/bootstrap.sh
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> Checking tools"
need() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1 — $2" >&2; MISSING=1; }; }
MISSING=0
need swift "install Xcode or the Command Line Tools (xcode-select --install)"
need clang "comes with Xcode Command Line Tools"
need xcodebuild "install Xcode from the App Store"
need iconutil "comes with macOS"
need sips "comes with macOS"
need xcodegen "brew install xcodegen (only needed for the app bundle, not for swift test)"
if [[ "$MISSING" -ne 0 ]]; then
  echo "Resolve the missing tools above and re-run." >&2
  exit 1
fi
swift --version | head -1
xcodebuild -version | head -1
echo "macOS $(sw_vers -productVersion) on $(uname -m)"

echo "==> App icon"
if [[ ! -f Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png ]]; then
  bash Scripts/make-icon.sh
else
  echo "already generated (run Scripts/make-icon.sh to regenerate)"
fi

echo "==> Xcode project"
xcodegen generate >/dev/null
echo "ClearMic.xcodeproj generated"

echo "==> Swift package"
swift package resolve

echo
echo "Ready. Next:"
echo "  Scripts/build.sh      build the package, the driver and ClearMic.app"
echo "  Scripts/test.sh       run all automated tests"
echo "  Scripts/run.sh        build and launch the app"
echo "  Scripts/install-driver.sh   one-time admin install of ClearMic's virtual microphone"
