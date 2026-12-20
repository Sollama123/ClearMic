#!/bin/bash
# Builds the ClearMic Virtual Mic driver and runs the host-less driver test (Driver/driver_smoke_test.c).
# Needs no admin rights, does not install anything and does not touch coreaudiod.
set -euo pipefail
cd "$(dirname "$0")/.."

bash Scripts/build-driver.sh >/dev/null
BUNDLE="$PWD/build/Driver/ClearMicVirtualMic.driver"

mkdir -p build/Driver
clang -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=13.0 \
  -framework CoreAudio -framework CoreFoundation -framework AudioToolbox \
  Driver/driver_smoke_test.c -o build/Driver/driver_smoke_test

exec "$PWD/build/Driver/driver_smoke_test" "$BUNDLE"
