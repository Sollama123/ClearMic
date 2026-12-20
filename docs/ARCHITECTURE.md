# ClearMic Architecture

ClearMic 0.3.0-beta.1 · macOS 13+ · MIT

## 1. Goals and constraints

- **Natural voice first**: noise reduction must not make speech robotic or dull.
- **Typing while speaking** is the most important case: keyboard clicks must not stick out of the processed speech while consonants survive.
- **Local only**: no network code, no telemetry, no recordings on disk by default.
- **Real-time**: C callbacks in the audio path, no Swift, no allocation, lock-free hand-off to the UI.
- **Honest state**: the app never shows "Running" unless the engine is actually running; missing devices are named.

## 2. Repository layout

```
Sources/CDSP/            C target (static library, SwiftPM target "CDSP")
  include/clearmic_dsp.h public C API (engine, config, presets, offline, capture/playback)
  src/engine.c           engine object, pipeline, presets, drift control, offline processing
  src/dsp_stages.c       high-pass, gate, leveler, limiter, transient suppressor, VAD glue
  src/resampler.c        32-tap Blackman-Harris windowed-sinc, 512 phases
  src/ring_buffer.c      SPSC ring with drift-aware target fill
  src/coreaudio_io.c     AUHAL capture + AUHAL playback (pure C callbacks)
  src/cm_internal.h      internal structs
  rnnoise/               vendored xiph/rnnoise v0.2 (BSD-3), model data 0b50c45
Sources/ClearMicCore/    SwiftPM library: business logic, no SwiftUI
Sources/clearmic-dsp/    CLI
App/ClearMicApp/         SwiftUI application (@main, views, AppModel, MeterStore)
App/Info.plist           bundle metadata incl. NSMicrophoneUsageDescription
App/ClearMic.entitlements  hardened runtime + audio-input entitlement
Driver/                  ClearMic Virtual Mic (own AudioServerPlugIn, C) + smoke test
Tests/CDSPTests/         engine / resampler / ring / quality tests + synthetic WAV fixtures
Tests/ClearMicCoreTests/ core logic tests
Resources/               original app icon (PNG, .icns, asset catalog)
Scripts/                 bootstrap, build, test, run, package, diagnose, driver, icon, fixtures
docs/                    this file + TESTING, CODE_AUDIT, ROADMAP, PRIVACY, VIRTUAL_MIC, notices, checklist
project.yml              XcodeGen spec for ClearMic.app
```

## 3. Audio path

```
                     ┌─────────────────────────── coreaudiod ───────────────────────────┐
 Voice ──► microphone │ AUHAL input unit (C callback, device rate)                        │
                     │        │ cm_capture_on_input → cm_engine_process_input(capture_rate)  │
                     │        ▼                                                          │
                     │   resampler (capture rate → 48 kHz) ──► ring buffer (SPSC)        │
                     │        │                                                          │
                     │        ▼  (render thread: AUHAL output unit, virtual mic rate)    │
                     │   cm_engine_render = resampler(out rate ← 48 kHz) ── DSP ──► out  │
                     │        │                                                          │
                     │        ▼                                                          │
                     │   ClearMic Virtual Mic (or BlackHole 2ch)  ──► call app reads it  │
                     └───────────────────────────────────────────────────────────────────┘
```

- **Capture** (`coreaudio_io.c`): input-only AUHAL unit on the selected microphone (input bus 1 enabled, output bus 0 disabled, client format on **Output scope of bus 1**, `kAudioOutputUnitProperty_SetInputCallback` on the global scope). The input callback pulls the samples with `AudioUnitRender(bus 1)` and calls `cm_engine_capture(engine, samples, frames, channels)` (the C API resamples into the engine's 48 kHz input ring). No locks, no allocation: the resampler and ring were allocated at engine creation. (A render callback on scope Input/bus 1 — the full-duplex pull model — is never invoked for an input-only unit; using it was the "live input is silent" bug, CODE_AUDIT A11.)
- **Render**: AUHAL output unit on the virtual microphone. Each render callback calls `cm_engine_render(engine, abl, frames)` → takes 48 kHz frames from the ring, runs the DSP, resamples to the output device rate (48 kHz for both our driver and BlackHole 2ch; any rate works through the resampler), and writes the buffer. The virtual device's rate drives the clock; the ring absorbs the difference (see §5).
- **Both callbacks are pure C** (`CM_NOINLINE`, no ObjC, no Swift). Swift only talks to the engine before start and after stop, or through lock-free atomic metric snapshots / a scope ring that the C side writes and the UI copies under a brief try-lock in `cm_engine_copy_scope_*`.

### DSP pipeline (order matters)

1. **Input guard**: non-finite samples → 0 (counted), input RMS/peak meters, clip counter.
2. **High-pass filter** (`hpfHz`, default 80 Hz): removes rumble/DC before RNNoise.
3. **RNNoise** (480-frame frames, 10 ms hop, model `0b50c45`): pitch filter + GRU; gives the denoised speech and a per-frame VAD probability. Skipped on quiet frames in Low Power mode (`low_power`: if input RMS below the quiet threshold and VAD low, reuse dry/decayed state; count `low_power_skips`). RNNoise introduces 960 samples (20 ms) of algorithmic delay; the pipeline compensates it so the reported latency is `960 + 24 = 984` samples at 48 kHz.
4. **Wet/dry mix by VAD**: full wet when speech probability is high, blending to dry when it is low — keeps natural room tone in pauses instead of the classic RNNoise "underwater" artefacts.
5. **Transient suppressor** (typing / clicks): see §4.
6. **Gate**: VAD-driven with hysteresis and hold (`gateThreshold`, `gateHoldMs`, `gateFloorDb`), smooth gain ride to `gateFloorDb` in silence.
7. **Leveler**: −20 dBFS RMS target, bounded boost (`levelerMaxBoostDb`), short-term gated so pauses do not pump.
8. **Limiter**: peak limiter at −1 dBFS (simple instantaneous-attack, slow-release design).
9. **Output gain** (`outputGainDb`, ±24 dB clamp in C, ±12 dB in the UI), **mute** (ramped, < −60 dBFS), **bypass** (skips 2–8 with zero latency).
10. **Metrics**: RMS/peak in and out, speech probability, gate/transient/leveler gain, wet mix, frames, underruns/overruns, non-finite, clipped, transient triggers, low-power skips, ring fill, drift ppm, DSP time avg/max, lock-free atomics flag.

### Presets

`engine.c` `kPresets[]` is the single source of truth (isolation strength, transient depth, gate threshold/floor/hold, HPF, leveler, limiter, low power). `cm_config_preset(profile, isolationOverride)` returns a clamped `cm_config`; `ProcessingProfile.presetConfig` in Swift reads it directly, and `AppSettings.selectProfile` applies it. `ConfigBuilder` clamps every field again on the way into the engine (`cm_config_clamp`), so a corrupted defaults file cannot push the DSP outside safe ranges.

## 4. Transient suppressor (typing while speaking)

Source: `Sources/CDSP/src/dsp_stages.c`, `cm_transient_state` in `cm_internal.h`.

- **Split**: complementary 2-way crossover at 500 Hz (`lp_low`) and 2 kHz (`lp_rest`): `low = LP500(x)`, `rest = x − low`, `mid = LP2000(rest)`, `high = rest − mid`. The bands sum exactly to the input, so the crossover itself adds no coloration.
- **Detector**: on the high band, a fast envelope (instant attack, 0.6 ms release) and a 40 ms slow envelope are tracked per sample. Every 8 samples (0.167 ms) the control block computes `ratio = env_fast / env_slow`, `activity = clamp((ratio − 2.2) / 2.0, 0, 1)` and zeroes it below −62 dBFS (digital silence has nothing to suppress). Keyboard clicks jump the ratio to 10–50; sibilants move it slowly and stay near 1.
- **Action**: gain targets `t_hi = −activity · effDepth`, `t_mid = −0.55 · activity · effDepth` where `effDepth = depth · (1 − 0.25 · speechProb)` (voice activity buys back up to 25 % depth), smoothed per sample (attack τ 0.12 ms, release τ 20 ms). The three bands are delayed by 24 samples (0.5 ms) so the attenuation is already engaged when the click's leading edge reaches the output. Total added latency: 24 samples.
- **Tuning history** (in `CODE_AUDIT.md`): a slower asymmetric reference and a "jump detector" were tried and reverted — the slow reference dulled sibilants (4–9 kHz −5.6 dB) and the jump detector false-triggered on consonants.
- Measured effect: typing prominence (2.5–9 kHz during click windows) 6.2 dB in → 2.4 / 1.3 / 0.8 / 0.4 dB out for Natural / Balanced / Maximum / Teaching; the stage alone contributes 5.4 dB (Balanced) / 6.5 dB (Teaching) of click-band reduction; sibilant band stays within ±2.6 dB of the clean speech output.

## 5. Sample-rate conversion and drift control

- **Resampler** (`resampler.c`): 32-tap Blackman-Harris sinc, 512 phases, cutoff 0.90, 4096-frame FIFO, zero net delay (the group delay is compensated in the phase indexing; an impulse at the same rate passes at 0.9 amplitude at the same sample, a 1 kHz sine at unity). `cm_resampler_push` only accepts what fits and returns the accepted count.
- **Ring buffer** (`ring_buffer.c`): single-producer / single-consumer, target fill ~25 ms (1200 frames at 48 kHz), drift controller nudges the resampler's integer sample position by ±1 frame to keep occupancy at target. The occupancy EMA uses `alpha = frames / 48000` (1 s smoothing at 48 kHz) so it is independent of callback size.
- **Tested**: 30 s simulated loopback with ±300…±500 ppm clock mismatch; average applied drift tracks the true ppm within ~5 ppm (±80 ppm assertion), ring fill stays in 784…1360 frames with zero underruns/overruns, swing ≤ 250 ppm. A real-time 3 s loop in `clearmic-dsp selftest` reports 0 underruns and 0 overruns.

## 6. Swift core (`Sources/ClearMicCore`)

| Type | Role |
|---|---|
| `AudioDeviceInfo`, `TransportType`, `DeviceSelection` | Value types for HAL devices; all selection rules pure & unit-tested: strict UID resolution (no silent fallback), microphones exclude virtual/aggregate/dead, built-in first then alphabetical; `virtualOutput(from:)` prefers ClearMic Virtual Mic, falls back to BlackHole 2ch |
| `AudioDeviceManager` | @MainActor HAL enumeration + property listeners (device list, default devices, alive, nominal rate), 250 ms debounce → `onDevicesChanged` |
| `DSPEngineHandle` | Owns the C engine pointer; create with rates + config; lock-protected `setConfig`; metrics snapshot; scope copies; in-memory test recording (≤ 20 s) |
| `OfflineProcessor` | Offline processing for tests/CLI, `processingLatencySamples = 984` |
| `AudioBackend` / `RunningEngine` / `CoreAudioBackend` | Protocol seam for the real graph; the backend owns `cm_capture_*`/`cm_playback_*` handles and stops them in a race-free order |
| `EngineController` | @MainActor state machine: `.stopped/.starting/.running/.needsPermission/.waitingForDevice/.missingVirtualMicrophone/.failed`. Idempotent `start()`, generation counter so a late start can never orphan an engine, `stop()` cancels tasks, `handleWake()`, `handleDevicesChanged()` (restart on rate change or vanished device), hot `applySettings()`, bounded reconnect loop (exponential backoff via `ReconnectPolicy`), injectable devices/permission/backend/sleeper/handle factory for tests |
| `AppSettings` | UserDefaults-backed (`clearmic.*` keys), every edit persists immediately and calls `onChange` → controller hot-applies |
| `ProcessingConfig` / `ProcessingProfile` | Swift mirror of `cm_config`; five profiles mapped to C presets |
| `CalibrationAdvisor` | Pure rules: speakUp / tooLoud / moveCloser / lowerGain / good, ±12 dB bounded suggestion, 0.1 dB rounded |
| `DiagnosticsFormatter`, `SystemInfo` | Plain-text report (no audio): routing, processing config, live counters, device list, recent events |
| `WAVEncoder`, `WAVDecoder` | Minimal WAV I/O: 16-bit PCM mono encode (round-to-nearest, rails at ±1.0), peak-normalised export; decode PCM 16/24/32 + float 32/64, multichannel → mono; rejects garbage |
| `HotKeyManager`, `HotKeySpec`, `LaunchAtLogin` | Carbon `RegisterEventHotKey` for ⌃⌥⌘M mute toggle (no Accessibility permission, no event taps); `SMAppService` launch at login |

## 7. App (`App/ClearMicApp`)

- `ClearMicApp` — `@main`: main `WindowGroup` (540×716 dashboard), `Window("ClearMic Settings")`, `MenuBarExtra` (icon changes with state, `.window` style popover), Engine menu commands (Start/Stop ⌘⇧R, Mute ⌘⇧M).
- `AppModel` (@MainActor ObservableObject) — owns `AppSettings`, `AudioDeviceManager`, `EngineController`, `HotKeyManager`, `MeterStore`; wires device-change/wake/terminate notifications, requests microphone permission via `AVCaptureDevice`, logs events, builds the diagnostics report, exposes `virtualOutput`/`isOwnVirtualMic`.
- `MeterStore` — 20 Hz (5 Hz when reduced) polling task on the main actor: metrics + scope copies (720 frames). Polling only; the audio thread never calls Swift.
- Views: `DashboardView` (status pill, banners for permission/virtual mic/errors, routing picker, Start/Stop + Mute, 5-segment profile picker, level meters + scope + metric chips, isolation slider, toggles, output gain, footer actions), `MenuBarView`, `SettingsView` (Form/grouped), `AudioTestView` + `TestSession` (records ≤ 20 s in memory via the engine's recording ring, plays original/enhanced through `AVAudioPlayer`, auto-mutes ClearMic output during playback, refuses playback when the system output is virtual, export only on explicit NSSavePanel), `CalibrationView` + `CalibrationSession` (3 s of averaged metrics → advisor), `DiagnosticsView`, `VirtualMicHelpView`, `MeterViews` (LevelMeterView, ScopeView Canvas, StatusPill).
- No networking frameworks are linked or imported anywhere in the app (`AppKit`, `SwiftUI`, `AVFoundation`, `Combine`, `ClearMicCore` only). The "Install BlackHole" link was removed in favour of the bundled own driver.

## 8. Virtual microphone driver

See [`VIRTUAL_MIC.md`](VIRTUAL_MIC.md). Summary: `Driver/cmm_virtual_mic.c` is an AudioServerPlugIn implementing one fixed device (2 ch, 48 kHz float32) with a 65 536-frame sample-time-indexed loopback ring, host-clock zero timestamps (period 16 384), and only `ReadInput`/`WriteMix` IO operations. `Scripts/build-driver.sh` builds a universal ad-hoc-signed bundle; `Scripts/build.sh` embeds it in `ClearMic.app/Contents/Resources`. On first launch `AppModel.onLaunch()` asks for microphone access if undecided, then calls `installVirtualMic()`: `osascript … with administrator privileges` shows the standard admin dialog, copies the driver to `/Library/Audio/Plug-Ins/HAL`, restarts `coreaudiod`, polls for the device and starts the engine. `Scripts/install-driver.sh` does the same by hand. ClearMic uses its own driver when present, otherwise BlackHole 2ch.

## 9. Concurrency model

- **Core Audio threads** (capture + render): pure C. No locks except a short state mutex inside the transient/timestamp internals where documented; atomics for metrics; SPSC ring for audio hand-off; a seqlock-style scope copy with a try-lock (`cm_engine_copy_scope_*` returns 0 if the writer is mid-copy).
- **Main actor**: controller, settings, device manager, app model, views. The controller never blocks on audio; it calls `dsp_handle.setConfig` (a short lock + atomic config swap).
- **Lifecycle ordering**: `start()` → `performStart()` builds the engine handle, then a `Task` yields once (so an immediate `stop()` wins) and starts the backend; a `generation` token rejects stale completions. `handleDevicesChanged()`/`handleWake()` stop and restart cleanly. The reconnect loop keeps a `reconnecting` flag so a `.microphoneUnavailable` thrown from inside the loop cannot spawn a second loop (a bug fixed in this cycle — see `CODE_AUDIT.md`).

## 10. Build system

- **SwiftPM** (`Package.swift`, tools 5.9, macOS 13): targets `CDSP` (C, excludes `rnnoise/x86`, defines `CM_VERSION`), `ClearMicCore`, `clearmic-dsp`, test targets `CDSPTests` (fixtures as `.copy("Fixtures")`), `ClearMicCoreTests`.
- **XcodeGen** (`project.yml`): app target `ClearMic` depends on the local package product `ClearMicCore`; Info.plist `App/Info.plist`; entitlements `App/ClearMic.entitlements` (hardened runtime, ad-hoc signed, `com.apple.security.device.audio-input`); asset catalog `Resources/Assets.xcassets` (`AppIcon` generated by `Scripts/make-icon.sh`).
- **Driver**: plain `clang -bundle` in `Scripts/build-driver.sh` (universal, ad-hoc signed), tested by `Scripts/test-driver.sh`.
- `ClearMic.xcodeproj` and `build/` are generated and git-ignored.

## 11. Failure modes and what the user sees

| Condition | Controller state | UI |
|---|---|---|
| Mic permission not granted | `.needsPermission` | orange banner "Allow Microphone"/"Open System Settings" |
| Saved microphone unplugged | `.waitingForDevice(msg)` + reconnect loop | banner, "Waiting…" button, auto-recovers when it returns, fails after the policy's attempts |
| No virtual microphone (neither own driver nor BlackHole) | `.missingVirtualMicrophone` | banner with **Install Virtual Microphone…** / **How…** / **Check Again** (first launch prompts for the admin install automatically), pill "Virtual mic missing" |
| Backend fails to start (device busy, Core Audio error) | `.failed(detail)` | banner with the error and Retry |
| Sample-rate change or device set change while running | restarts the graph in place | state returns to Enhancing |
| Wake from sleep with a device gone | stops + restarts | as above |
