# ClearMic

**ClearMic 0.3.0-beta.1** — a native macOS microphone enhancer that reduces keyboard typing, mouse clicks, fan and desk noise in real time while keeping your voice natural. It runs locally on your Mac and feeds call apps (Zoom, Meet, Discord, Teams, …) through a virtual microphone.

SwiftUI app + Swift core + C real-time DSP (RNNoise, VAD-based gates, transient suppressor, leveler, limiter) + ClearMic's own virtual microphone driver. No Electron, no web UI, no cloud, no telemetry, no recordings on disk by default.

**Website:** <https://sollama123.github.io/ClearMic/> — plain HTML, CSS and vanilla JS in [`site/`](site/), published by GitHub Pages on every push to `main` ([`.github/workflows/pages.yml`](.github/workflows/pages.yml)). The account root <https://sollama123.github.io/> forwards to it (a single page in [`Sollama123/Sollama123.github.io`](https://github.com/Sollama123/Sollama123.github.io) that also keeps the `#section` hash). No framework, no build step, no external requests. To preview locally, open `site/index.html` or run `python3 -m http.server 8000 --directory site`. The hero is a working reproduction of the app's dashboard (Simple / More modes, profile tabs, Start/Stop, Mute, Bypass) wired to the same rendered clips as the `#hear` studio. What each image and audio clip is, and how it was made: [`site/assets/README.md`](site/assets/README.md).

---

## Status at a glance

| Area | State | Evidence |
|---|---|---|
| C DSP engine (pipeline, presets, drift control) | Implemented, compiled, tested | 37 Swift tests (`CDSPTests`), CLI `selftest` 13/13 PASS |
| Swift core (settings, device selection, controller, WAV, calibration, diagnostics) | Implemented, compiled, tested | 81 Swift tests (`ClearMicCoreTests`) |
| CLI (`clearmic-dsp info / selftest / process / bench / live`) | Implemented, compiled, tested | `selftest` PASS; `bench` numbers below; `live` runs the real capture → virtual-mic graph |
| SwiftUI app bundle | Implemented, compiled, launched, live audio verified | `xcodebuild` BUILD SUCCEEDED; dashboard shows **Enhancing** with live input (In −54.9 dBFS) routed MacBook Air Microphone → ClearMic Virtual Mic |
| Live microphone capture (AUHAL input) + in-memory recording | **VERIFIED** (macOS 27.0.1, arm64) | `clearmic-dsp live --seconds 3 --record`: input RMS −51.9 dBFS, 301 frames, 0 underruns, ring fill 1226/1200; recording 3.02 s, original RMS −47.8 dBFS, processed −70.6 dBFS; exit 0 (gate closed = ambient only). A capture bug found by this test is fixed (CODE_AUDIT A11) |
| Virtual microphone driver (own AudioServerPlugIn, MIT) | Implemented, compiled, host-less tested | `Scripts/test-driver.sh`: 94/94 checks PASS (loads the bundle as a CFPlugIn and drives the vtable) |
| Driver loaded by `coreaudiod` and listed as an audio device | **VERIFIED** (macOS 27.0.1, arm64) | app's first-launch admin prompt installed the bundled driver; `system_profiler SPAudioDataType` lists **ClearMic Virtual Mic** (2 in / 2 out, 48 kHz, Virtual); `swift Scripts/live-loopback-check.swift` → `LOOPBACK OK` (1 kHz 0.25 tone in → peak 0.250 out, silent when idle); dashboard showed **Enhancing** |
| Call apps (Zoom / Meet / Discord / Teams) recording from ClearMic Virtual Mic | **NOT VERIFIED** | needs joining a real call in each app — `docs/HARDWARE_CHECKLIST.md` §6 |
| Microphone permission prompt (TCC) | Granted on this Mac during testing | system prompt shown on first launch; grant → engine starts |
| Acoustic echo cancellation | Deferred | see `docs/ROADMAP.md` |
| Notarization / Developer ID signing | Deferred | ad-hoc signed local beta only |

Full status table with what is implemented vs compiled vs tested vs hardware-verified: end of this file and `docs/TESTING.md`.

---

## Requirements

- macOS 13 Ventura or later (built and smoke-tested on macOS 27.0.1, arm64; universal arm64 + x86_64 binaries).
- Xcode 15+ / Swift 5.9+ toolchain, `xcodegen` (`brew install xcodegen`) for the app bundle.
- For the app to feed call apps: ClearMic's **virtual microphone** (included in this repository, see [Virtual microphone](#virtual-microphone)).

## Quick start

```bash
git clone <your fork of this repo> ClearMic && cd ClearMic
Scripts/bootstrap.sh          # checks tools, generates the icon + Xcode project, resolves packages
Scripts/test.sh               # all automated tests (Swift x2, C self-test, driver test)
Scripts/build.sh              # package + driver + ClearMic.app (Debug);  --release for Release
Scripts/run.sh                # build and launch the app
```

Install the virtual microphone once (admin password required, nothing is downloaded):

```bash
Scripts/install-driver.sh     # copies ClearMicVirtualMic.driver into /Library/Audio/Plug-Ins/HAL
Scripts/uninstall-driver.sh   # removes it again
```

Then open ClearMic. There is no setup wizard: the dashboard opens, macOS asks for microphone access once (the system prompt), ClearMic asks for your admin password once to copy its bundled virtual microphone driver into place, and then it starts. Choose **ClearMic Virtual Mic** as the microphone in your call app and keep your speakers/headphones as the system output. (Prefer doing the driver step by hand or on a locked-down Mac? `Scripts/install-driver.sh` and **Install Virtual Mic.command** do the same thing.)

## Virtual microphone

macOS only lets audio-server plug-in drivers installed in `/Library/Audio/Plug-Ins/HAL` appear as input devices, so *some* driver is the only way to hand enhanced audio to Zoom, Meet, Discord or Teams.

- **ClearMic Virtual Mic** is ClearMic's own driver, source in [`Driver/cmm_virtual_mic.c`](Driver/cmm_virtual_mic.c) (MIT). It publishes one fixed-format device (2 ch, 48 kHz, float32) that loops whatever is written to its output stream straight to its input stream. No third-party download, no GPL code.
- **BlackHole 2ch** is still supported as a *fallback* if you already have it installed; ClearMic prefers its own driver when both are present.
- The driver is embedded inside `ClearMic.app` (`Contents/Resources/ClearMicVirtualMic.driver`). On first launch the app copies it to `/Library/Audio/Plug-Ins/HAL` after the standard macOS admin-password dialog (`osascript … with administrator privileges`), restarts `coreaudiod`, waits for the device and starts. Nothing is downloaded. Manual alternatives: `Scripts/install-driver.sh` or double-click **Install Virtual Mic.command** in the packaged release folder.
- Details, design and troubleshooting: [`docs/VIRTUAL_MIC.md`](docs/VIRTUAL_MIC.md).

## What ClearMic does with your audio

```
Microphone ──► AUHAL capture ──► resample to 48 kHz ──► DSP engine ──► drift/rate control ──► resample back ──► virtual microphone
                                                          │
                                      HPF → RNNoise → transient suppressor → gate → leveler → limiter → gain / mute / bypass
```

- **RNNoise** (BSD-3, vendored in `Sources/CDSP/rnnoise`) removes stationary noise; it is skipped on quiet frames in Low Power mode.
- **Transient suppressor** (`Sources/CDSP/src/dsp_stages.c`) detects impulsive clicks (typing while you speak) with a fast/slow high-band envelope ratio in three phase-aligned bands and attenuates the high and mid bands by up to 8/12/16/20 dB (Natural / Balanced / Maximum / Teaching) with a 0.5 ms look-ahead. It is what makes the "typing while speaking" case work.
- **Gate** (VAD-driven, hysteresis + hold) and **leveler** (−20 dBFS target, bounded boost) keep quiet background out and the level steady.
- **Bypass** passes audio through with only the safety filtering and zero processing latency.

Measured behaviour, including the numbers behind every claim, is in [`docs/TESTING.md`](docs/TESTING.md) and `logs/quality-metrics.txt`.

### Profiles

| Profile | Intended use | Isolation | Transient depth | Gate threshold / hold | Leveler |
|---|---|---|---|---|---|
| Natural | light touch, keeps room tone | 0.60 | 8 dB | 0.45 / 220 ms | off |
| Balanced (default) | everyday calls | 0.85 | 12 dB | 0.40 / 160 ms | on (max +9 dB) |
| Maximum | strongest noise removal | 1.00 | 16 dB | 0.40 / 120 ms | on (max +12 dB) |
| Teaching | live classes, demos: typing while speaking | 0.95 | 20 dB | 0.40 / 180 ms | on (max +10 dB) |
| Low Power | skips RNNoise on silence, saves battery | 0.75 | 10 dB | 0.40 / 160 ms | off |

Preset values come from one table in C (`Sources/CDSP/src/engine.c`, `kPresets`), exposed through `cm_config_preset()` — the Swift side never duplicates them.

## Project layout

```
Sources/CDSP/          C real-time DSP: engine.c, dsp_stages.c, resampler.c, ring_buffer.c, coreaudio_io.c, rnnoise/ (vendored)
Sources/ClearMicCore/  Swift core (SwiftPM library): settings, device selection, engine controller, WAV, calibration, diagnostics, hotkey
Sources/clearmic-dsp/  CLI: info | selftest | process | bench | live
App/ClearMicApp/       SwiftUI app: dashboard, menu bar, settings, audio test, calibration, diagnostics, help
App/Info.plist, App/ClearMic.entitlements
Driver/                ClearMic's own AudioServerPlugIn virtual microphone (C) + host-less test
Tests/CDSPTests/       Engine, ring/resampler, quality tests + WAV fixtures (see PROVENANCE.md)
Tests/ClearMicCoreTests/  Settings, device selection, reconnect, controller, WAV, calibration, diagnostics, hotkey
Scripts/               bootstrap, build, test, run, package, diagnose, build-driver, test-driver, install-driver, uninstall-driver, make-icon
docs/                  ARCHITECTURE, CODE_AUDIT, ROADMAP, TESTING, PRIVACY, VIRTUAL_MIC, THIRD_PARTY_NOTICES, HARDWARE_CHECKLIST
site/                  the public website: index.html, styles.css, app.js, assets/ (screenshots, favicon, audio renders)
.github/workflows/     ci.yml (tests + app build) and pages.yml (deploy site/ to GitHub Pages)
project.yml            XcodeGen spec for ClearMic.app
logs/                  measured quality metrics and verification logs from the build machine (local, git-ignored)
```

## Scripts

| Script | What it does |
|---|---|
| `Scripts/bootstrap.sh` | Tool checks, icon generation, `xcodegen generate`, `swift package resolve` |
| `Scripts/build.sh [--release]` | Swift package, virtual mic driver, `ClearMic.app` |
| `Scripts/test.sh [--quick]` | `swift test`, C engine `selftest`, driver test |
| `Scripts/run.sh` | Build if needed and `open` the app |
| `Scripts/build-driver.sh` / `test-driver.sh` | Build the driver bundle / run its 94 host-less checks |
| `Scripts/install-driver.sh` / `uninstall-driver.sh` | Manual one-time install/removal of the driver (asks for your password); the app does the install itself on first launch |
| `swift Scripts/live-loopback-check.swift` | Plays a 1 kHz tone into the installed ClearMic Virtual Mic and records it back through `coreaudiod` (needs the driver installed, ClearMic stopped) |
| `Scripts/package.sh [--no-dmg]` | Verifies version coherence, builds Release → `dist/ClearMic-<version>/`, `.zip`, `.dmg`, `SHA256SUMS.txt` (ad-hoc signed) |
| `Scripts/check-version.sh` | Verifies the version string matches across `App/Info.plist`, `project.yml`, `Package.swift`, and `clearmic_dsp.h` |
| `Scripts/make-icon.sh` | Regenerate the original icon (`Scripts/make_icon.swift` → PNG → `.icns` + asset catalog) |
| `Scripts/diagnose.sh [--save file]` | Local read-only diagnosis: tools, devices, driver presence, hints |
| `Scripts/make-fixtures.sh` | Regenerate the deterministic synthetic WAV fixtures |

## Testing

`Scripts/test.sh` runs everything that does not need audio hardware or admin rights:

- **37** `CDSPTests` (engine lifecycle, latency, ring buffer, resampler, drift controller, typing-while-speaking quality, mouse, fan, clicks-only, speech preservation, profile scaling, bypass transparency, muted-recording regression).
- **81** `ClearMicCoreTests` (settings persistence/clamping, mute never persisted, device selection rules incl. ClearMic Virtual Mic and BlackHole fallback, reconnect policy, controller lifecycle with a fake backend, WAV codec, calibration advisor, diagnostics, hotkey spec, profile metadata, driver-install helpers, key-event filter).
- **13** C engine self-test checks (`clearmic-dsp selftest`).
- **94** virtual microphone driver checks (CFPlugIn load, property model, IO start/stop, timestamps, bit-exact loopback incl. ring wrap, stale-read silence).

Numbers, method, fixtures and what is **not** covered are in [`docs/TESTING.md`](docs/TESTING.md).

## Privacy

Audio is processed only on this Mac. No accounts, no network code in the app, no telemetry, no recordings on disk by default (the in-memory Audio Test is discarded when its window closes; export happens only when you choose a location). Diagnostics contain no audio. Details: [`docs/PRIVACY.md`](docs/PRIVACY.md).

## Known limitations (beta)

- Call apps (Zoom / Meet / Discord / Teams), macOS 13–15 hardware, Intel Macs, 44.1 kHz clients, and a 60-minute soak test are not yet verified. (`coreaudiod` loading and live loopback of ClearMic Virtual Mic are verified on macOS 27.0.1 arm64.)
- Acoustic echo cancellation is not included (use headphones, or your call app's echo cancellation).
- The app is ad-hoc signed, not notarized: on another Mac the first launch needs right-click → Open.
- Latency is fixed at 20.5 ms (984 samples at 48 kHz) for the processed path; Low Power varies slightly.
- English only; accessibility labels are present on the main controls but keyboard navigation of the whole UI has not been audited.

## Handoff deliverables

`handoff/` holds local generated handoff PDFs and is git-ignored; keep those files out of routine commits.

## Documentation

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — how it is built and why
- [`docs/TESTING.md`](docs/TESTING.md) — how it is verified, with measured numbers
- [`docs/CODE_AUDIT.md`](docs/CODE_AUDIT.md) — defects found and fixed, remaining risks
- [`docs/ROADMAP.md`](docs/ROADMAP.md) — what's next, in priority order
- [`docs/VIRTUAL_MIC.md`](docs/VIRTUAL_MIC.md) — the virtual microphone driver
- [`docs/PRIVACY.md`](docs/PRIVACY.md), [`docs/THIRD_PARTY_NOTICES.md`](docs/THIRD_PARTY_NOTICES.md), [`docs/HARDWARE_CHECKLIST.md`](docs/HARDWARE_CHECKLIST.md)
- [`CHANGELOG.md`](CHANGELOG.md), [`CONTRIBUTING.md`](CONTRIBUTING.md), [`SECURITY.md`](SECURITY.md)

## License

ClearMic is MIT-licensed (see [`LICENSE`](LICENSE)). RNNoise is BSD-3-Clause (`docs/THIRD_PARTY_NOTICES.md`). ClearMic bundles no third-party driver: BlackHole 2ch is only detected at runtime if you already installed it.

---

## Deliverable status (20 items)

| # | Deliverable | Implemented | Compiled | Tested | Hardware-verified |
|---|---|---|---|---|---|
| 1 | C DSP engine (pipeline, presets, drift control) | yes | yes | yes (37 tests + selftest) | no |
| 2 | Transient suppressor for typing while speaking | yes | yes | yes (fixture quality tests) | no |
| 3 | Resampler + drift control | yes | yes | yes (resampler + 30 s drift test) | no |
| 4 | Core Audio capture/playback (AUHAL, C callbacks) | yes | yes | no (needs devices) | no |
| 5 | Swift core library | yes | yes | yes (81 tests) | n/a |
| 6 | Engine controller lifecycle / reconnect / hot-apply | yes | yes | yes (fake backend) | no |
| 7 | CLI (`info`, `selftest`, `process`, `bench`, `live`) | yes | yes | yes (`live` also verified real capture → virtual mic on this Mac) | n/a |
| 8 | SwiftUI app (dashboard, meter, scope) | yes | yes | launched + rendered screenshot | no |
| 9 | Menu bar item + hotkey + launch at login | yes | yes | hotkey spec unit-tested; UI not | no |
| 10 | Settings + persistence | yes | yes | yes (persistence/clamp tests) | n/a |
| 11 | Audio Test (in-memory), Calibration, Diagnostics, virtual-mic help (no onboarding wizard — dashboard opens directly) | yes | yes | logic unit-tested; UI rendered | no |
| 12 | ClearMic virtual microphone driver (own, MIT) | yes | yes | host-less 94/94 checks + live loopback `LOOPBACK OK` | loaded by coreaudiod on macOS 27.0.1 arm64, listed by `system_profiler`; not yet on other macOS versions / Intel |
| 13 | BlackHole 2ch fallback detection | yes | yes | yes (selection tests) | no |
| 14 | Original app icon | yes | yes | rendered, in bundle (`AppIcon.icns`) | n/a |
| 15 | Scripts (bootstrap/build/test/run/package/diagnose + driver) | yes | n/a | build, test, build-driver, test-driver, package, diagnose run here; bootstrap/run/install-driver not run end-to-end | n/a |
| 16 | Tests: 37 CDSP + 81 core + driver | yes | yes | all pass here | n/a |
| 17 | Docs (ARCHITECTURE, CODE_AUDIT, ROADMAP, TESTING, PRIVACY, THIRD_PARTY_NOTICES, VIRTUAL_MIC, HARDWARE_CHECKLIST) | yes | n/a | reviewed | n/a |
| 18 | CI workflow, issue/PR templates | yes | GitHub Actions runs 50696215358 (main) and 50696989761 (PR branch): `macos-15` tests and Release app build passed; the retired `macos-14` runner was removed from `.github/workflows/ci.yml` | partial | n/a |
| 19 | Packaging (dist folder, ZIP, DMG) | yes | yes | produced locally: `dist/ClearMic-0.3.0-beta.1/`, ZIP 6.4 MB, DMG 6.6 MB; `codesign --verify` passes (ad-hoc) | not on a second Mac |
| 20 | Real-device verification (driver in coreaudiod, live loopback, TCC grant) | yes | n/a | **done on this Mac** (macOS 27.0.1 arm64): driver installed by the app, listed, `LOOPBACK OK`, dashboard Enhancing; call apps + speech-through-chain still **not done** | partial |
