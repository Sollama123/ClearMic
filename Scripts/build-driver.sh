#!/bin/bash
# Builds ClearMic's own virtual microphone driver (AudioServerPlugIn) from Driver/.
# Output: build/Driver/ClearMicVirtualMic.driver  (universal arm64 + x86_64, ad-hoc signed)
# This script only compiles; it never installs anything into /Library.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT_DIR="${1:-build/Driver}"
BUNDLE="$OUT_DIR/ClearMicVirtualMic.driver"
mkdir -p "$BUNDLE/Contents/MacOS"

echo "==> Building ClearMicVirtualMic.driver"
clang -bundle -fPIC -O2 \
  -Wall -Wextra -Wno-unused-parameter \
  -mmacosx-version-min=13.0 \
  -arch arm64 -arch x86_64 \
  -framework CoreAudio -framework CoreFoundation -framework AudioToolbox \
  Driver/cmm_virtual_mic.c \
  -o "$BUNDLE/Contents/MacOS/ClearMicVirtualMic"

cp Driver/ClearMicVirtualMic-Info.plist "$BUNDLE/Contents/Info.plist"

# Ad-hoc signature: Apple Silicon only loads signed code into coreaudiod, and an ad-hoc
# signature is enough for a locally built driver. Replace with your Developer ID for release.
codesign --force --sign - --timestamp=none "$BUNDLE" >/dev/null 2>&1 || \
  codesign --force --sign - "$BUNDLE"

echo "==> Built $BUNDLE"
lipo -archs "$BUNDLE/Contents/MacOS/ClearMicVirtualMic"
codesign -dv "$BUNDLE" 2>&1 | grep -E "Identifier|Signature|Format" || true
