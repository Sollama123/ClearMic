#!/bin/bash
# Runs every automated check that does not need audio hardware, admin rights or a user session:
#   1. the C engine self-test (bypass length, latency, 3 s real-time loop, mute, atomics)
#   2. the SwiftPM test suites (CDSPTests + ClearMicCoreTests)
#   3. the virtual microphone driver test (loads the .driver bundle into this process, no coreaudiod)
#
#   usage: Scripts/test.sh [--quick]   (--quick skips the real-time self-test loop)
set -euo pipefail
cd "$(dirname "$0")/.."

QUICK=0
[[ "${1:-}" == "--quick" ]] && QUICK=1

echo "==> SwiftPM tests"
swift test 2>&1 | grep -E "Test Suite 'All tests'|Executed [0-9]+ tests|error:|failed" | tail -12
# pipefail is on, but we grep: capture swift test's own status through PIPESTATUS
status=${PIPESTATUS[0]}
if [[ "$status" -ne 0 ]]; then
  echo "swift test failed (exit $status)" >&2
  exit "$status"
fi

if [[ "$QUICK" -eq 0 ]]; then
  echo
  echo "==> C engine self-test"
  swift build >/dev/null
  BIN="$(swift build --show-bin-path)/clearmic-dsp"
  "$BIN" selftest
fi

echo
echo "==> Virtual microphone driver test"
bash Scripts/test-driver.sh 2>&1 | tail -6
