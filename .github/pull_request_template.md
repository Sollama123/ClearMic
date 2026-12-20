## What and why

<!-- One or two paragraphs. Link the issue. -->

## How it was verified

<!-- Be specific and honest: what did you run, on what hardware/macOS? -->

- [ ] `Scripts/test.sh` passes locally (Swift tests, C self-test, driver checks)
- [ ] `Scripts/build.sh` succeeds (if app or package changed)
- [ ] `Scripts/test-driver.sh` passes (if `Driver/` changed)
- [ ] New or changed DSP behaviour has a quality test or measurement in the PR (before/after numbers)
- [ ] Docs / CHANGELOG updated
- [ ] **Not** verified on hardware (list what the reviewer or a later run must check here):

## Checklist

- [ ] No allocation, locking, logging or Swift/ObjC on the audio threads
- [ ] No network, telemetry, or on-disk recordings added
- [ ] No change to third-party licenses without updating `docs/THIRD_PARTY_NOTICES.md`
- [ ] Claims in docs match what was actually run
