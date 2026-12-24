# Changelog

All notable changes to ClearMic. Format loosely follows Keep a Changelog; versions are pre-1.0.

## [Unreleased]

### Added
- **The hero window is interactive again** (`site/`), now matching the 0.4.0 one-window layout: the switch plays/pauses the real rendered clip, the four **Noise removal** buttons switch the render (Light, Balanced, Strong, Typing), **Mute** silences it, and the **Your mic** / **Call hears** bars are drawn from each clip's peak envelope. It shares the audio elements and state with the `#hear` studio below (its fixture buttons choose the clip, its Listening to switch chooses Original or With ClearMic). Show Me How…, Test My Voice… and Settings only show a note here; the static `app-light.png` / `app-dark.png` remains the no-JS fallback.

### Changed
- **Website rebuilt on a generated design system** (ui-ux-pro-max skill; `design-system/clearmic/MASTER.md` + `tokens.css`): Flat Design — no shadows, gradients or blur — on a pale-teal paper with dark teal ink, teal states and a single orange call to action. Two-column Swiss section heads, the app window framed with a title bar, 2px rule markers on the problem points, flat profile cards, a dark terminal-style build block, a bold outlined beta panel and a slimmer FAQ; fully fluid from 375 px. Accessibility pass: every text pair measured ≥ 4.5:1 in light and dark, visible 3 px focus ring, hover effects gated to fine pointers, press feedback, and all motion removed under `prefers-reduced-motion`. Deviations from the generated spec, on purpose: system font stack instead of the Inter webfont (no external requests), and the orange token is the CTA while teal stays the brand/state colour.

## [0.4.0-beta.1]

### Changed
- **One window, one switch.** On/off, microphone, four choices (Light, Balanced, Strong, Typing), two level bars and how to pick ClearMic in your call app. The Simple/More modes, scope, metric chips and Calibration are gone; the rest moved to Settings.
- Low Power is a battery switch instead of a fifth profile (a saved Low Power profile is migrated).
- The virtual microphone driver is installed only when you press **Install…**, and Settings can now remove it.
- Bypass no longer survives a relaunch (mute already did not).
- Website: real window images instead of the clickable replica, canonical URL, sitemap, robots.txt; unused images and clips removed.

### Fixed
- Output devices not running at 48 kHz, or with large buffers, underran continuously.
- One capture stall could cause a stream of clicks; the safety buffer is now rebuilt.
- Low Power could replay audio from before a silent stretch.
- Sleep/wake, a replugged microphone or a restarted `coreaudiod` could leave ClearMic running but silent; it now reopens the devices.
- Choosing another microphone while running now switches to it.
- A Bluetooth microphone that changes sample rate when opened is handled.
- A failed driver copy was reported as success.
- While waiting for a disconnected microphone the switch now stays on, so you can turn it off; choosing another microphone ends the wait.
- A cancelled driver removal turns ClearMic back on; a voice test no longer hangs if devices change while recording.
- A missing microphone now keeps being waited for instead of ending in an error.

### Fixed
- **Audio Test "Enhanced" take was silent, and mute stuck on after it** (found from a user report that recording a test / testing the Maximum profile muted the live voice): the Audio Test Record button set `settings.muted = true` while *recording*, so the enhanced recording (copied from the post-mute output) was digital silence and the live output stayed muted. The window only cleared mute in "Done", so closing it any other way left `clearmic.muted = true` persisted in UserDefaults across relaunches. Now: the A/B recording taps the enhanced signal after gain + limiter and before the mute ramp (`rec_stage` in `Sources/CDSP/src/engine.c`), auto-mute applies only during playback and is undone on finish / stop / close / Done, and `muted` is never persisted (`AppSettings` forces it off at launch and removes a stale key). New tests: `EngineTests.testRecordingKeepsEnhancedSignalWhileMuted` (muted engine: live output < −80 dBFS, enhanced take ≈ −15.8 dBFS Maximum / −17.4 dBFS Balanced vs −19.6 dBFS input) and `AppSettingsTests.testMuteNeverSurvivesRelaunch`.
- **Multi-channel capture scratch buffer overflow** in `Sources/CDSP/src/coreaudio_io.c` (A13): `cm_capture_create()` now allocates `CM_IO_SCRATCH_FRAMES * CM_IO_MAX_CAPTURE_CHANNELS` (8 ch) floats, stores explicit `scratch_cap`, validates negotiated/actual channel counts, and clamps callback frame counts to `scratch_cap / ch` on both capture and playback.
- **Driver IO race and UB hardening** in `Driver/cmm_virtual_mic.c` (A14): hold `gStateLock` across `ReadInput`'s ring `memcpy` (matching `WriteMix`), range-check sample times before casting `Float64` to `int64_t`, and guard `CMM_Release()` against underflow.
- **`driverSourceURL()` checkout fallback path** was off by one directory (A15); now walks 5 levels up to `build/Driver/ClearMicVirtualMic.driver`.
- **CI and build script robustness** (A16): removed retired `macos-14` runner from `.github/workflows/ci.yml` (kept `macos-15`, which passed in run `50696215358`); added embedded-driver check, `codesign --verify --deep --strict`, and `Scripts/check-version.sh` to CI; fixed `Scripts/build.sh` so `xcodebuild` failures are no longer masked by `grep || true`; removed stale "(or its onboarding)" wording in `Scripts/package.sh` and stale comment in `Scripts/install-driver.sh`; fixed stale ring-target comment in `Sources/CDSP/src/engine.c`.

### Added
- **Simple dashboard mode** (`clearmic.simpleMode`, on by default for new installs): the dashboard opens as a shorter window (540 × 408) with status, routing, Start/Stop, Mute, the profile picker, the isolation slider and a Test… button — no live meters, tuning switches, output gain or extra buttons. **More controls** (bottom of the simple dashboard), the collapse button in the full dashboard header, or **Settings › General › Simple interface** switch back to the full dashboard; the choice persists. The audio, menu bar item and Settings window are identical in both modes. New test: `AppSettingsTests.testSimpleModeTogglePersistsAcrossInstances`.
- **Interactive dashboard demo on the website hero** (`site/`): a working reproduction of the app's dashboard with Simple / More modes, wired to the real rendered clips (profile tabs, Start/Stop, Mute, Bypass), sharing its audio session with the `#hear` studio; controls that only exist in the app say so in the demo caption.
- **Website and GitHub Pages deploy** (`site/`, `.github/workflows/pages.yml`): plain HTML/CSS/vanilla JS, no build step, no external requests; published at <https://macshed.github.io/ClearMic/>.
- Extracted pure app-side helpers (`DriverInstall` and `KeyEventFilter`) into `ClearMicCore` with 12 unit tests in `Tests/ClearMicCoreTests/AppHelpersTests.swift` (80 `ClearMicCoreTests` total; `Scripts/test.sh` and CI pass).
- `Scripts/check-version.sh` verifying version coherence across `App/Info.plist`, `project.yml`, `Package.swift`, and `Sources/CDSP/include/clearmic_dsp.h`, wired into `Scripts/package.sh` and CI.
- `Scripts/package.sh` now writes `dist/SHA256SUMS.txt`.

### Changed
- **Website design pass** (`site/`, following the design-engineering rules in `emil-design-eng`): one paper background instead of alternating tinted bands, elevated cards (studio, profiles, stats, app shots, FAQ, CTA with an accent tint), larger display type with muted lead paragraphs, and a quiet motion system — custom easing tokens (`--ease-out`, `--ease-in-out`), press feedback (`scale(0.97)`) on every button, hover effects gated behind `(hover: hover) and (pointer: fine)`, 140–420 ms durations, lists that cascade in (`.reveal--stagger`, 45 ms steps), a clip-path draw-in for the hero signal band, an animated plus/marker and height transition on FAQ items (asymmetric: 300 ms opening, 200 ms closing; browsers without `interpolate-size` just snap), a rotating menu icon, `@starting-style` for the mobile menu and demo toast, a translucent header that gains its hairline once the page scrolls, and the studio now marks the panel you are actually hearing. Reduced motion keeps colour fades and drops every transform and size animation. Nothing else moved: same copy, same assets, same fallback.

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
  toggles, output gain, banners), menu bar item, Settings window, in-memory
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
- Not yet verified in real call apps (Zoom/Meet/Discord/Teams), on macOS 13–15 hardware / Intel Macs, or in a 60-minute soak test. (`coreaudiod` load and live loopback of ClearMic Virtual Mic are verified on macOS 27.0.1 arm64.)
- No acoustic echo cancellation.
- Ad-hoc signed, not notarized; English only; UI click-through not done in the build environment.
