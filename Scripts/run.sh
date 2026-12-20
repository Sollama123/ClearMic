#!/bin/bash
# Builds the app (if needed) and launches it. Launches the real app bundle, so macOS will ask
# for microphone permission the first time you start enhancement.
#
#   usage: Scripts/run.sh [--no-build]
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/DerivedData/Build/Products/Debug/ClearMic.app"
if [[ "${1:-}" != "--no-build" || ! -d "$APP" ]]; then
  bash Scripts/build.sh
fi
echo "==> Launching $APP"
open "$APP"
