#!/bin/bash
# Prints a local diagnosis of the ClearMic setup: system, toolchain, audio devices, whether the
# virtual microphone driver is installed, and hints for the common failure modes.
# Reads only; changes nothing. Contains no audio.
#
#   usage: Scripts/diagnose.sh [--save <file>]
set -uo pipefail
cd "$(dirname "$0")/.."

SAVE=""
if [[ "${1:-}" == "--save" && -n "${2:-}" ]]; then SAVE="$2"; fi
run() {
  echo "ClearMic diagnose — $(date '+%Y-%m-%d %H:%M:%S')"
  echo "System: macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion 2>/dev/null || echo '?')) on $(uname -m)"
  echo "Kernel: $(uname -r)"
  echo

  echo "== Toolchain"
  if command -v swift >/dev/null 2>&1; then echo "swift: $(swift --version 2>&1 | head -1)"; else echo "swift: MISSING"; fi
  if command -v xcodebuild >/dev/null 2>&1; then echo "xcodebuild: $(xcodebuild -version 2>/dev/null | head -1)"; else echo "xcodebuild: MISSING"; fi
  if command -v xcodegen >/dev/null 2>&1; then echo "xcodegen: $(xcodegen --version 2>&1 | head -1)"; else echo "xcodegen: missing (needed only for the app bundle)"; fi
  if command -v clang >/dev/null 2>&1; then echo "clang: $(clang --version | head -1)"; else echo "clang: MISSING"; fi
  echo

  echo "== Build outputs"
  [[ -d "build/DerivedData/Build/Products/Debug/ClearMic.app" ]] && echo "app (Debug):   build/DerivedData/Build/Products/Debug/ClearMic.app" || echo "app (Debug):   not built yet"
  [[ -d "build/DerivedData/Build/Products/Release/ClearMic.app" ]] && echo "app (Release): build/DerivedData/Build/Products/Release/ClearMic.app" || echo "app (Release): not built yet"
  [[ -d "build/Driver/ClearMicVirtualMic.driver" ]] && echo "driver:        build/Driver/ClearMicVirtualMic.driver" || echo "driver:        not built yet (Scripts/build-driver.sh)"
  echo

  echo "== Virtual microphone driver"
  DEST="/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver"
  if [[ -d "$DEST" ]]; then
    echo "installed: $DEST"
    codesign -dv "$DEST" 2>&1 | grep -E "Identifier|Signature" | sed 's/^/  /' || true
  else
    echo "ClearMic Virtual Mic: NOT installed in /Library/Audio/Plug-Ins/HAL"
    echo "  install it once with: Scripts/install-driver.sh  (asks for your admin password)"
  fi
  if [[ -d "/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver" ]]; then
    echo "BlackHole 2ch: installed (used as a fallback when ClearMic's own driver is absent)"
  else
    echo "BlackHole 2ch: not installed (optional fallback only)"
  fi
  echo "  HAL folder: $(ls /Library/Audio/Plug-Ins/HAL 2>/dev/null | tr '\n' ' ')"
  echo

  echo "== Engine / CLI"
  BIN="$(swift build --show-bin-path 2>/dev/null)/clearmic-dsp"
  if [[ -x "$BIN" ]]; then
    "$BIN" info 2>&1 | sed 's/^/  /'
    echo
    echo "-- devices seen right now (via Core Audio HAL)"
    if command -v system_profiler >/dev/null 2>&1; then
      system_profiler SPAudioDataType 2>/dev/null | grep -E "^\s{8}[A-Za-z].*:$|Input Channels|Output Channels|Default Input|Default Output|Transport" | sed 's/^/  /' | head -40
    fi
  else
    echo "clearmic-dsp not built yet (swift build)"
  fi
  echo

  echo "== Hints"
  echo "  - 'Virtual microphone not installed': run Scripts/install-driver.sh, then Check Again in ClearMic."
  echo "  - 'Microphone permission required': System Settings > Privacy & Security > Microphone > enable ClearMic, then Start."
  echo "  - Nothing in the meeting app's microphone list: quit and reopen the app after installing the driver; check Sound settings."
  echo "  - Audio keeps dropping out: check Diagnostics inside ClearMic for underruns and the ring fill."
  echo "  - No audio at all in the meeting app: make sure it selects 'ClearMic Virtual Mic' (not BlackHole / not the physical mic)."
  echo "  - Driver won't load after an update: re-run Scripts/install-driver.sh (it replaces the old copy) and restart coreaudiod."
}

if [[ -n "$SAVE" ]]; then
  run >"$SAVE" 2>&1
  echo "Saved diagnosis to $SAVE"
  tail -n +1 "$SAVE" | head -5
else
  run
fi
