# ClearMic Code Audit — 0.3.0-beta.1

This audit covers the code written for this release (C DSP, Swift core, app, driver, scripts).
Each finding lists what was wrong, the fix, and how it is now covered. Nothing here is a silent
"looks fine": every item is either fixed with a test or listed under **Remaining risks**.

## A. Defects found and fixed

### A1. Reconnect loop could cancel and restart itself forever (EngineController)
- **Symptom**: with a saved microphone that was unavailable, `backend.start` throws
  `.microphoneUnavailable` → `performStart()` called `scheduleReconnect()` from *inside* the
  reconnect loop's own task. `scheduleReconnect()` cancels the current `reconnectTask` (itself),
  starts a new one with `attempt = 0`, and the attempt counter never passes 1 — an endless retry
  that also leaked tasks.
- **Fix** (`EngineController`): `reconnecting` flag plus a `reconnectToken`; `performStart()` only
  schedules a reconnect when `!reconnecting`; the loop sets `reconnecting = true` and clears it
  in a `defer` only if its token is still current; `start()`/`stop()` invalidate the token.
- **Coverage**: `testMissingSavedMicrophoneWaitsAndRetriesThenFails` (asserts exactly 3 backend
  attempts with backoff [10, 20, 20] ms and `.failed("…still unavailable…")`),
  `testStopCancelsAPendingReconnect`, `testBackendErrorsMapToTheRightStates` (mic-unavailable retries).

### A2. Restart after a device change did nothing while the old state said "running"
- **Symptom**: `handleDevicesChanged()` stopped the running engine, set `running = nil`, then called
  `performStart()`. `performStart()` starts with `guard state != .running, state != .starting else
  { return }` — state was still `.running`, so no new engine was ever started. The UI stayed
  "Enhancing" with no audio. Same in the sample-rate-change path; `handleWake()` already reset the
  state and was fine.
- **Fix**: set `state = .stopped` after tearing down the engine in both `handleDevicesChanged()`
  branches before calling `performStart()`.
- **Coverage**: `testDeviceRateChangeWhileRunningRestartsTheEngine` (old engine stopped, 2 backend
  calls, `.running`), `testDevicesChangedRestartsWhenARunningDeviceDisappears`.

### A3. `ReconnectPolicy` produced negative delays for negative inputs
- **Symptom**: `maxDelay = max(baseDelay, maxDelay)` used the *unclamped* parameter, so
  `ReconnectPolicy(baseDelay: -1, maxDelay: -5)` yielded `maxDelay = -1` and `delay(forAttempt:)`
  returned −1 s (the sleeper happened to clamp it to 0, masking the bug in behaviour but not in
  value).
- **Fix**: clamp `baseDelay` first, then `maxDelay = max(clampedBase, maxDelay)`.
- **Coverage**: `testCustomPolicyClampsInvalidValues`, `testDelaysNeverDecreaseAndNeverExceedCap`.

### A4. Zero-attempt policy turned "waiting for device" into an immediate failure
- **Symptom**: `scheduleReconnect()` with `maxAttempts == 0` skipped its loop and set
  `.failed("…still unavailable…")` straight away, so `handleWake()`/`handleDevicesChanged()` had
  nothing to retry from and the banner was misleading (the user never asked for retries).
- **Fix**: only report failure when `policy.maxAttempts > 0`; otherwise stay in
  `.waitingForDevice` so wake / device-change events can still recover it.
- **Coverage**: `testWaitingStateMessageIsUserReadable`,
  `testHandleWakeRetriesInAWaitingOrMissingDeviceState`, `testDevicesChangedRestartsWhenARunningDeviceDisappears`.

### A5. WAV encoder quantisation was biased and asymmetrical with the decoder
- **Symptom**: `WAVEncoder.encode` used `Int16(clamped * 32767.0)` (truncation toward zero) while
  `WAVDecoder` divides by 32768. A 0.999 sample decoded as 0.99896 (−1.3 LSB), and `+1.0` mapped
  to 0.99997 while `−1.0` mapped to −1.0.
- **Fix**: round to nearest on a ±32768 scale and clamp to `[−32768, 32767]`, so ±1.0 hit the exact
  rails and a round trip is within half an LSB.
- **Coverage**: `WAVCodecTests` round trip (16 samples × 3 rates), header layout, clamping,
  normalisation, empty input, garbage/unsupported input, stereo downmix.

### A6. Wrong external link in the app
- **Symptom**: the "Install BlackHole…" button opened `https://existentialaudio.github.io/BlackHole/`
  — a URL written from memory that returns **404**. Nothing redirected to it; it was simply wrong.
- **Fix**: the link and the BlackHole *requirement* were removed entirely. ClearMic now ships its
  own virtual microphone driver (see B1); the app opens no URL at all.
- **Verification**: `grep -rn "existentialaudio" App Sources` → no matches.

### A7. Transient suppressor tuning regressions (caught by the quality suite, reverted)
- **Slower asymmetric slow envelope** (rise 200 ms / fall 35 ms): sibilant band (4–9 kHz) dropped
  −5.6 dB on clean speech and click prominence *worsened* (Natural 3.3 dB vs 2.4 dB) — reverted to
  the 40 ms symmetric reference.
- **Jump detector** (0.5 ms envelope ratio) for click onsets: false-triggered on sibilants and,
  critically, broke the fan-under-speech metric (−2.5 dB instead of +12 dB) because the 12 ms hold
  kept the suppressor engaged through pauses — reverted.
- **Lesson recorded in the code comment**: a slower reference makes the detector treat sustained
  sibilants as transients; the fast/slow *ratio* is the right discriminator, and the mid-band
  attenuation (0.55 × depth) is what protects consonants without hurting sibilants (measured
  −0.0 dB on 4–9 kHz for Balanced).

### A8. Measurement bugs in the quality tests (not engine bugs)
- **Fan-under-speech** originally measured all 20 ms windows where the clean speech was quiet,
  including the tails right after a word while the gate was still open and the leveler still
  boosted. That measured the tail, not the noise floor. Fixed by requiring the previous 100 ms to
  be quiet as well ("settled pauses", 47 windows); the fixture also yields 11.5–29.0 dB of low-band
  rumble reduction in those pauses.
- **Drift test**: the earlier failing drift check used `Int(512 * (1 + ppm·1e-6))` — integer
  truncation turned a 200 ppm request into a 1953 ppm mismatch (beyond the ±1500 clamp) — and the
  assertion compared against `−ppm` instead of `ppm`. The controller was correct; the test now uses
  a fractional accumulator and averages over 1200 ticks. Result: within ~5 ppm, 0 underruns.
- **Bypass residual correlation** expected > 0.99 although the resamplers remain in the signal path
  (corr 0.9996 on the fixture, 0.965 for the click residual). Threshold corrected to 0.9 with a
  comment; bypass latency is still exactly 0.

### A9. App window had no height
- **Symptom**: the dashboard's `ScrollView` had only `.frame(width: 540)`, so the window opened
  450 pt tall showing a third of the content.
- **Fix**: fixed content height 716 pt (`.windowResizability(.contentSize)`); verified by window
  capture of the running app.

### A10. Small imprecisions
- `DiagnosticsFormatter.describe(.missingVirtualMicrophone)` said "BlackHole 2ch not installed"
  regardless of which virtual microphone is used → now "Virtual microphone not installed".
- Test helper `FakeBackend` held a meaningless `config` field → removed.
- `CalibrationAndDiagnosticsTests` imported Carbon, whose `Set` type shadows `Swift.Set`; replaced
  the set-cardinality assertions with pairwise comparisons.

### A11. Live microphone capture produced no callbacks (meters and Audio Test were silent)
- **Symptom**: the dashboard showed `Enhancing` but In/Out stayed at −120 dBFS, the Audio Test recorded nothing, and `clearmic-dsp live` reported `last input block 0 frames, frames 0, recording 0 frames` while the output unit's render callback fired normally. Found by running the real capture → virtual-mic graph on the Mac after the driver was installed (`clearmic-dsp live --record`).
- **Root cause** (`Sources/CDSP/src/coreaudio_io.c`, `cm_capture_create`): two AUHAL input mistakes. (1) The client stream format was set on `kAudioUnitScope_Input, bus 1` — that is the *device* side; the client side of the input bus is `kAudioUnitScope_Output, bus 1`. (2) The callback was registered with `kAudioUnitProperty_SetRenderCallback` on scope Input/bus 1, which is the full-duplex "pull" model; for an input-only unit the HAL notifies through `kAudioOutputUnitProperty_SetInputCallback` (global scope, element 0) and the callback pulls samples with `AudioUnitRender(bus 1)`. Both calls returned noErr, so nothing failed loudly; the unit "ran" and never called back.
- **Fix**: format set/read on `kAudioUnitScope_Output, 1`; callback registered with `kAudioOutputUnitProperty_SetInputCallback` on `kAudioUnitScope_Global, 0`. The existing callback body (which already calls `AudioUnitRender(bus 1)` into the preallocated scratch `AudioBufferList`) is unchanged and still does no allocation or locking.
- **Coverage**: `clearmic-dsp live --seconds 3 --record` → input RMS −51.9 dBFS, 301 ten-ms frames, 0 underruns, ring fill 1226/1200, recording 3.02 s with original RMS −47.8 dBFS; exit 0. The app's dashboard now shows live input (In −54.9 dBFS). The C self-test only exercises the simulated loop, so this class of bug needs the `live` command on real devices (documented in `docs/TESTING.md`). `Scripts/test.sh` still passes (36 + 68 + 13 + 94 checks).

### A12. Every keystroke made macOS beep while the ClearMic window was focused
- **Symptom**: typing letters with ClearMic frontmost played the system alert sound ("Funk") — the app has no text input, so AppKit answered unhandled keyDown events with `NSBeep()`.
- **Fix** (`App/ClearMicApp/ClearMicApp.swift`): `ClearMicAppDelegate` installs a local `NSEvent` monitor (`UnhandledKeyBeepSilencer`) that swallows plain `keyDown`/`keyUp` (no Command/Control/Option) for keys not in the navigation/activation set (space, return, enter, esc, tab, delete, arrows, home/end/page, F1–F12), while letting every shortcut and any text field / save-panel field editor pass through. Nothing in ClearMic handles plain typing, so nothing is lost; ⌘Q, ⌘⇧R, ⌘⇧M and the Carbon ⌃⌥⌘M hotkey are unaffected.
- **Not interactively re-tested** (pointer/keyboard injection not used); pure predicate extracted to `KeyEventFilter` in `ClearMicCore` with unit tests (`KeyEventFilterTests`).

### A13. Capture scratch buffer overflow on multi-channel capture (`coreaudio_io.c`)
- **Symptom / risk**: `cm_capture_create()` allocated `io->scratch` for only `CM_IO_SCRATCH_FRAMES` (8192) floats (1 channel), while channel negotiation accepted up to 8 channels and `cm_capture_au_callback()` clamped `n` only to `CM_IO_SCRATCH_FRAMES`. On any capture device that rejected mono and delivered 2–8 channels with large callbacks, `AudioUnitRender` would write `n * ch * sizeof(float)` bytes past the end of `io->scratch` on the real-time thread.
- **Fix** (`Sources/CDSP/src/coreaudio_io.c`): define `CM_IO_MAX_CAPTURE_CHANNELS` (8) and `CM_IO_MAX_PLAYBACK_CHANNELS` (2), store explicit `scratch_cap` (floats) on both `cm_capture_io` and `cm_playback_io`, allocate `CM_IO_SCRATCH_FRAMES * max_ch` floats for capture as well as playback, validate `actual.mChannelsPerFrame <= max_ch` after `AudioUnitGetProperty`, preserve the negotiated channel count as fallback, and clamp `n` to `scratch_cap / ch` in both callbacks.
- **Verification**: macOS build, `swift test`, `clearmic-dsp selftest` and the Release app build pass on macOS 27.0.1 arm64 (CI run 50696989761). No test forces a multi-channel AUHAL format, so the overflow path itself is not directly exercised.

### A14. Driver `ReadInput` ring copy race, non-finite sample-time cast, and refcount underflow (`Driver/cmm_virtual_mic.c`)
- **Symptom / risk**: in `CMM_DoIOOperation()`, the `ReadInput` path unlocked `gStateLock` *before* copying from `gRing`, allowing concurrent `WriteMix` or `CMMClearRing()` calls to race with the read. Both `ReadInput` and `WriteMix` also cast `Float64` sample times straight to `int64_t` (UB for NaN/Inf/out-of-range values). `CMM_Release()` decremented `gRefCount` without guarding against 0 underflow.
- **Fix**: hold `gStateLock` across the `ReadInput` `memcpy` (matching `WriteMix`), guard `inputStart`/`outputStart` to `[-1e15, 1e15]` (returning silence / error otherwise), and guard `if (gRefCount > 0)` in `CMM_Release()`.
- **Verification**: `Scripts/test-driver.sh` 94/94 checks pass on macOS 27.0.1 arm64 (CI run 50696989761); the fake host is single-threaded, so the race is not stress-tested.

### A15. Driver source checkout fallback path was off by one directory
- **Symptom**: `AppModel.driverSourceURL()` walked 4 `deletingLastPathComponent()` steps up from `.../build/DerivedData/Build/Products/<config>/ClearMic.app`, yielding `.../build/DerivedData/Driver/...` instead of `.../build/Driver/...` (masked whenever `Contents/Resources/ClearMicVirtualMic.driver` was embedded).
- **Fix**: moved candidate resolution into `DriverInstall.candidateSourceURLs(bundleURL:resourceURL:)` walking 5 levels up to `.../build/Driver/ClearMicVirtualMic.driver`.
- **Coverage**: `DriverInstallTests.testCandidateSourceURLsFollowPriorityOrderAndWalkUpToBuildRoot` and `testFindSourceURLWithTemporaryFilesystem` pass in `Scripts/test.sh` and CI run 50696989761.

### A16. CI `macos-14` runner retired; `Scripts/build.sh` masked `xcodebuild` failures; stale comments
- GitHub Actions run `50696215358` failed the `macos-14` job immediately (`The configuration 'macos-14-arm64-us-default' is not supported`) while `macos-15` tests and Release app build both passed. Updated `.github/workflows/ci.yml` to run on `macos-15`, added `bash Scripts/check-version.sh`, verified the embedded driver and `codesign --verify --deep --strict` in the `app` job.
- `Scripts/build.sh` previously piped `xcodebuild` into `grep ... || true`, allowing a failed rebuild to succeed if a stale `ClearMic.app` remained in `DerivedData`. It now logs to a temp file and propagates `xcodebuild`'s exit status (printing the last 30 lines on failure).
- `Scripts/package.sh` now runs `Scripts/check-version.sh`, removes stale "(or its onboarding)" wording from `Install Virtual Mic.command`, and writes `dist/SHA256SUMS.txt`.
- `Scripts/install-driver.sh` header comment updated (no longer claims the app never installs the driver).
- `Sources/CDSP/src/engine.c` top comment updated (`1200 samples (25 ms)` instead of stale `1440 samples (30 ms)`).

## B. Design changes made during the audit

### B1. BlackHole dependency replaced by ClearMic's own driver
- **Before**: ClearMic required BlackHole 2ch (GPL-3.0, third-party download) and linked users to
  its site from inside the app.
- **After**: `Driver/cmm_virtual_mic.c` is our own MIT-licensed AudioServerPlugIn (see
  `VIRTUAL_MIC.md`). ClearMic prefers it; BlackHole 2ch is detected only as an optional fallback
  for users who already have it. The app no longer links to, downloads or bundles anything
  third-party. This also removes a licensing problem: shipping a GPL-3 driver inside an MIT project
  distribution would have needed GPL compliance review.
- **Verification**: 94 host-less checks pass (`Scripts/test-driver.sh`); 9 device-selection tests
  cover preference order, name-only recognition, missing output channels and dead devices.

### B2. Honest state everywhere
- `EngineController` sets `.running` only after `backend.start` returns a `RunningEngine`;
  `stop()` increments the generation so a late `start` completion stops the new engine.
- Missing virtual microphone and missing permission are distinct states with distinct banners.
- The Audio Test refuses playback when the system output is virtual and auto-mutes ClearMic's
  output while playing so the comparison cannot loop back into the virtual microphone.

### B3. Pure app-side driver-install and key-filter helpers moved into `ClearMicCore`
- **Before**: `driverSourceURL()`, `shellQuoted()`, `appleScriptEscaped()`, cancel/error formatting, and the beep-silencer pass-through predicate lived directly inside `App/ClearMicApp/`, so SwiftPM tests could not exercise them.
- **After**: extracted to `Sources/ClearMicCore/DriverInstall.swift` and `Sources/ClearMicCore/KeyEventFilter.swift`, delegated to from `AppModel.swift` and `ClearMicApp.swift`, and covered by `Tests/ClearMicCoreTests/AppHelpersTests.swift` (12 tests; `Scripts/test.sh` and CI pass).

## C. Remaining risks and known limitations

| # | Risk | Impact | Mitigation / plan |
|---|---|---|---|
| C1 | ~~Driver not loaded by `coreaudiod`~~ — **resolved on macOS 27.0.1 arm64**: the app's first-launch admin prompt installed the bundled driver, `coreaudiod` loaded the ad-hoc-signed bundle, `system_profiler` lists ClearMic Virtual Mic, and `Scripts/live-loopback-check.swift` → `LOOPBACK OK` | Remaining: untested on macOS 13–15 / Intel, 44.1 kHz clients, and inside real call apps | `HARDWARE_CHECKLIST.md` §2, §6; BlackHole fallback still works |
| C2 | `AudioServerPlugIn` is a legacy API Apple has left unchanged for years (not deprecated, but not modern either) | Future macOS could tighten it | Roadmap: evaluate Core Audio taps / DriverKit; keep the driver isolated in one file |
| C3 | Driver takes a small `pthread_mutex` in `DoIOOperation` (read watermark check, write copy) and `GetZeroTimeStamp` | Theoretical priority-inversion glitch if another thread holds the lock while preempted | Critical sections are a few dozen instructions and the only other holder is `StartIO/StopIO` on a non-RT thread; hosts copy this pattern; the lock is untouched by Swift |
| C4 | App bundle is ad-hoc signed, no hardened-runtime Developer ID, no notarization | Gatekeeper "unidentified developer" on other Macs | Documented; first launch via right-click → Open; roadmap |
| C5 | No sandbox entitlement file beyond hardened runtime + audio-input (app is not sandboxed) | App could access files broadly, though it does not | Code imports no file APIs except the user-chosen Export SavePanel; sandboxing would require a XPC/audio-driver story — roadmap |
| C6 | Low Power mode skips RNNoise on quiet frames, so impulse latency there is ~326 samples instead of 984 | Latency differs by mode | Intentional; documented; exact-latency test excludes low-power |
| C7 | Bypass is not bit-exact (resamplers stay in the path: corr 0.9996) | Inaudible (−0.01 dB RMS, 8–20 kHz −0.0 dB) | Documented; bypass latency is exactly 0 |
| C8 | Limiter is a simple instantaneous-attack design (no look-ahead) | Could clip on > +12 dB transients for one sample | Limiter ceiling −1 dBFS, output gain clamp; roadmap: look-ahead limiter |
| C9 | One profile change writes several defaults keys → several `updateConfig` calls | Redundant atomic config swaps, no audible effect | Noted; harmless; coalescing is a cleanup |
| C10 | UI was only verified by launching and capturing the window; first-launch permission prompt, Audio Test playback, Calibration session and Settings interactions were not clicked through (pointer control is not permitted without asking) | Visual/layout and flow bugs possible | Views are thin wrappers over unit-tested logic; `HARDWARE_CHECKLIST.md` covers manual UI passes |
| C11 | No echo cancellation | Speaker use may echo in calls | Documented; use headphones or call-app AEC; roadmap |
| C12 | English-only strings; no VoiceOver audit; no keyboard-shortcut for every control | Accessibility gap | Labels exist on main controls; audit on roadmap |
| C13 | `find`/`scripts` assume zsh/bash on macOS; `Scripts/test.sh` pipes `swift test` through grep (status via `PIPESTATUS`) | Portability | Scripts are macOS-only by design; CI runs the same commands |
| C14 | `logs/` and `build/` are local artifacts; CI does not upload audio | — | `.gitignore` excludes `logs/`, `build/`, `dist/`, `ClearMic.xcodeproj` |
