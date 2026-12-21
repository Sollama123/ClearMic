#!/bin/bash
# Installs ClearMic's own virtual microphone driver (build/Driver/ClearMicVirtualMic.driver)
# into /Library/Audio/Plug-Ins/HAL, where macOS loads virtual audio devices from, then restarts
# coreaudiod so the device shows up.
#
# One-time admin step. Nothing is downloaded. ClearMic can install the bundled driver itself
# via the standard macOS admin dialog on first launch (or from the dashboard banner); this script
# is the manual command-line alternative.
#
#   usage: Scripts/install-driver.sh [--yes] [--no-build]
set -euo pipefail
cd "$(dirname "$0")/.."

ASSUME_YES=0
NO_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    --no-build) NO_BUILD=1 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

DEST_DIR="/Library/Audio/Plug-Ins/HAL"
DEST="$DEST_DIR/ClearMicVirtualMic.driver"

if [[ "$NO_BUILD" -eq 0 ]]; then
  bash Scripts/build-driver.sh >/dev/null
fi
if [[ ! -d "build/Driver/ClearMicVirtualMic.driver" ]]; then
  echo "Driver bundle not found at build/Driver/ClearMicVirtualMic.driver" >&2
  exit 1
fi

echo "ClearMic Virtual Mic installer"
echo "  source:      build/Driver/ClearMicVirtualMic.driver"
echo "  destination: $DEST"
echo "  This copies the driver into a system folder (needs your admin password) and restarts"
echo "  coreaudiod so macOS picks up the new device. Existing audio briefly interrupts."
echo

if [[ "$ASSUME_YES" -ne 1 ]]; then
  read -r -p "Continue? [y/N] " answer
  case "${answer:-}" in
    y|Y|yes|YES) ;;
    *) echo "Cancelled. Nothing was changed."; exit 1 ;;
  esac
fi

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  SUDO=""
else
  SUDO="sudo"
fi

$SUDO mkdir -p "$DEST_DIR"
$SUDO rm -rf "$DEST"
$SUDO cp -R "build/Driver/ClearMicVirtualMic.driver" "$DEST"
$SUDO chown -R root:wheel "$DEST"
$SUDO chmod -R go-w "$DEST"

if [[ ! -d "$DEST" ]]; then
  echo "Install failed: $DEST was not created." >&2
  exit 1
fi

echo "==> Restarting coreaudiod so the device is registered"
$SUDO killall coreaudiod 2>/dev/null || true
sleep 2

echo
echo "Installed: $DEST"
echo "Next: open ClearMic and press Check Again (or reopen your call app) — “ClearMic Virtual Mic”"
echo "should now appear in the microphone list. To remove it, run Scripts/uninstall-driver.sh."
