#!/bin/bash
# Removes ClearMic's virtual microphone driver from /Library/Audio/Plug-Ins/HAL and restarts
# coreaudiod so the device disappears. Leaves BlackHole (if installed) untouched.
#
#   usage: Scripts/uninstall-driver.sh [--yes]
set -euo pipefail

ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

DEST="/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver"

if [[ ! -d "$DEST" ]]; then
  echo "ClearMicVirtualMic.driver is not installed in /Library/Audio/Plug-Ins/HAL — nothing to remove."
  exit 0
fi

echo "This removes $DEST (needs your admin password) and restarts coreaudiod."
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
$SUDO rm -rf "$DEST"
$SUDO killall coreaudiod 2>/dev/null || true
sleep 1
echo "Removed. “ClearMic Virtual Mic” will no longer appear in audio apps."
