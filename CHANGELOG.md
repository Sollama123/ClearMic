# Changelog

All notable changes to ClearMic. Format loosely follows Keep a Changelog; versions are pre-1.0.

## [0.3.0-beta.1] — 2026-12-19

First public beta. Native macOS 13+ microphone enhancer: SwiftUI app, Swift core, C real-time DSP.

### Added
- **C DSP engine** (`Sources/CDSP`): high-pass → RNNoise (vendored v0.2, model 0b50c45) with
  VAD-mixed wet/dry → three-band transient suppressor → VAD gate → leveler (−20 dBFS target) →
  limiter → output gain / mute / bypass. Five profiles from one C preset table (Natural, Balanced,
  Maximum, Teaching, Low Power). Windowed-sinc resampler (32-tap, 512 phases) + sample-time ring
  buffer with drift control. Pure-C AUHAL capture/playback. Metric snapshot via atomics, scope
  ring, in-memory test recording (≤ 20 s).
- **Swift core** (`ClearMicCore`): `EngineController` state machine (start/stop races, bounded
  reconnect with backoff, wake, device-change restarts, hot-apply), `AppSettings`, device
  selection rules, `ReconnectPolicy`, `CalibrationAdvisor`, `DiagnosticsFormatter`, `WAVEncoder`/
  `WAVDecoder`, `HotKeySpec`/`HotKeyManager` (⌃⌥⌘M), `LaunchAtLogin`.
- **SwiftUI app** (`App/ClearMicApp`): dashboard (meters, scope, profile picker, isolation slider,
  toggles, output gain, banners), menu bar item, Settings window, 4-step onboarding, in-memory
  Audio Test with auto-mute and explicit export, Calibration, Diagnostics, virtual-mic help.
- **ClearMic Virtual Mic**: our own MIT-licensed AudioServerPlugIn driver (`Driver/cmm_virtual_mic.c`)
  publishing a fixed 48 kHz stereo float32 loopback device, plus build / test / install / uninstall
  scripts. BlackHole 2ch remains supported as an optional fallback when already installed.
- **CLI** `clearmic-dsp`: `info`, `selftest`, `process`, `bench`.
- **Tests**: 36 `CDSPTests`, 68 `ClearMicCoreTests`, 94 driver checks, 13 self-test checks.
  Deterministic synthetic WAV fixtures with provenance.
- **Scripts**: `bootstrap.sh`, `build.sh`, `test.sh`, `run.sh`, `package.sh`, `diagnose.sh`,
  `build-driver.sh`, `test-driver.sh`, `install-driver.sh`, `uninstall-driver.sh`, `make-icon.sh`,
  `make-fixtures.sh`.
- **Docs**: README, ARCHITECTURE, TESTING, CODE_AUDIT, ROADMAP, PRIVACY, VIRTUAL_MIC,
  HARDWARE_CHECKLIST, THIRD_PARTY_NOTICES, fixture provenance; CHANGELOG, CONTRIBUTING, SECURITY.
- **CI**: GitHub Actions workflow running `swift test`, the C self-test and the driver test on
  macOS. Issue templates, PR template.
- Original app icon generated from `Scripts/make_icon.swift`.

### Removed
- The 4-step onboarding wizard ("first launch should be zero steps"): launching ClearMic now
  opens the dashboard directly, triggers the macOS microphone permission prompt automatically if
  undecided, and starts the engine as soon as access is granted. Missing virtual microphone or
  denied permission are shown as dashboard banners with **Install Virtual Microphone…** /
  **How…** / **Check Again** / **Open System Settings** buttons. The `clearmic.onboardingCompleted`
  setting was removed.

### Changed
- The virtual microphone driver is now embedded in `ClearMic.app/Contents/Resources` and installed
  automatically on first launch: the app shows the standard macOS admin-password dialog
  (`osascript … with administrator privileges`), copies the driver to `/Library/Audio/Plug-Ins/HAL`,
  restarts `coreaudiod`, waits for **ClearMic Virtual Mic** and starts. Nothing is downloaded; the
  password goes only to macOS's own dialog. Cancelling leaves the system untouched and the banner
  offers **Install Virtual Microphone…**. `Scripts/live-loopback-check.swift` was added to verify
  the installed driver through the real HAL.
- First live verification of the driver under `coreaudiod` (macOS 27.0.1 arm64): device listed by
  `system_profiler`, loopback `LOOPBACK OK`, dashboard **Enhancing**.

### Fixed (during the 0.3.0 cycle, see docs/CODE_AUDIT.md)
- **Live microphone capture was silent** (meters stuck at −120 dBFS, Audio Test recorded nothing, the
  engine reported `capturing` with 0 input callbacks): the input-only AUHAL registered a render
  callback on scope Input/bus 1 and set the client format on the wrong scope. Now uses
  `kAudioOutputUnitProperty_SetInputCallback` (global) + `AudioUnitRender(bus 1)` and the format on
  `kAudioUnitScope_Output, bus 1` (A11). Verified live: `clearmic-dsp live --record` captures
  −51.9 dBFS input and records 3.02 s; dashboard shows live input.
- **Keystrokes beeped** while a ClearMic window was focused (AppKit's unhandled-key alert sound):
  a local event monitor now swallows plain typing for keys the UI does not use, leaving shortcuts,
  navigation keys and text fields untouched (A12).
- New `clearmic-dsp live [--seconds N] [--mic name] [--out name] [--record]` diagnostic: runs the
  real capture → DSP → virtual-output graph and prints RMS, frame counts, underruns and ring fill.

- Reconnect loop re-entering itself on `.microphoneUnavailable` (now guarded by `reconnecting` flag).
- Device-change / sample-rate restart not starting a new engine while state was still `.running`.
- `ReconnectPolicy` could yield negative delays for negative inputs.
- Zero-attempt policy turned a waiting state into an immediate failure.
- WAV encoder rounding / scale asymmetry with the decoder.
- Wrong third-party link in the app (removed together with the link).
- Transient suppressor experiments that dulled sibilants (reverted, documented).

### Known limitations
- Not hardware-verified: driver under `coreaudiod`, real microphones, Zoom/Meet/Discord/Teams.
- No acoustic echo cancellation.
- Ad-hoc signed, not notarized; English only; UI click-through not done in the build environment.
