# Contributing to ClearMic

Thanks for wanting to make ClearMic better. This is a small codebase with strong rules about the
audio path and honest reporting.

## Ground rules

- **The audio thread is sacred**: code called from Core Audio callbacks (`Sources/CDSP/src/*.c`)
  must not allocate, lock for long, log, block, or call Swift/ObjC. New DSP goes into
  `dsp_stages.c` with state in `cm_internal.h`, allocation only in `cm_engine_create`.
- **No network, no telemetry, no recordings on disk by default.** PRs that add networking or
  persistence of audio need a very good reason and a privacy doc update.
- **No claim without a measurement.** If you change DSP behaviour, add or update a test in
  `Tests/CDSPTests/QualityTests.swift` (thresholds, not hashes) and paste before/after numbers from
  `swift test --filter CDSPTests.QualityTests` into the PR description.
- **Report honestly**: "compiled" is not "tested", "tested" is not "verified on hardware". Say what
  you ran.
- Keep the language plain and the UI honest: never show a running state that is not real.

## Getting set up

```bash
Scripts/bootstrap.sh
Scripts/test.sh          # everything that does not need hardware
Scripts/build.sh         # app bundle (needs xcodegen)
Scripts/run.sh
```

- Swift 5.9+, Xcode 15+, `xcodegen` for the app. The package alone builds with `swift build`.
- The driver builds with `clang` (`Scripts/build-driver.sh`) and is tested without admin rights
  (`Scripts/test-driver.sh`). Do not commit build products.

## Making a change

1. Open an issue or start a draft PR describing the problem and how you will know it is fixed.
2. Add a failing test first (Swift tests for core logic / DSP quality; driver checks in
   `Driver/driver_smoke_test.c` for the driver).
3. Make the smallest change that passes. Update docs (`docs/`, README) and `CHANGELOG.md`.
4. Run `Scripts/test.sh` and `Scripts/build.sh`. If you touch `Driver/`, run `Scripts/test-driver.sh`.
5. If you change a profile preset (`kPresets` in `engine.c`), refresh `docs/TESTING.md` numbers too.
6. Describe what you verified and what you could not (hardware, permission prompts) in the PR.

## Style

- C: C11, 4 spaces, `cm_` prefix for public API, `static` for file-local helpers, no VLAs, no
  recursion in the audio path. Warnings must stay at zero (`-Wall -Wextra`).
- Swift: SwiftUI views stay thin; business logic goes into `ClearMicCore` and gets a unit test.
  `@MainActor` for UI/controller types, pure value types for rules.
- Docs: plain English, concrete numbers, no marketing.

## Commit messages

Imperative subject under ~72 characters, a body explaining *why* and how it was verified when it
is not obvious. Example:

```
Suppress typing clicks without dulling sibilants

Fast/slow ratio in the high band with mid-band attenuation; a slower
reference and a jump detector both dulled 4-9 kHz speech and were reverted.
QualityTests typing prominence 2.4/1.3/0.8/0.4 dB (was 6.2 dB in).
```
