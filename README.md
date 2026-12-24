# ClearMic

**ClearMic 0.4.0-beta.1** — a native macOS microphone enhancer that reduces keyboard typing, mouse clicks, fan and desk noise in real time while keeping your voice natural. It runs locally on your Mac and feeds call apps (Zoom, Meet, Discord, Teams, …) through a virtual microphone.

SwiftUI app + Swift core + C real-time DSP (RNNoise, VAD-based gates, transient suppressor, leveler, limiter) + ClearMic's own virtual microphone driver. No Electron, no web UI, no cloud, no telemetry, no recordings on disk by default.

**Website:** <https://macshed.github.io/ClearMic/> — plain HTML, CSS and vanilla JS in [`site/`](site/), published by GitHub Pages on every push to `main` ([`.github/workflows/pages.yml`](.github/workflows/pages.yml)). No framework, no build step, no external requests. Its design system is in [`design-system/clearmic/`](design-system/clearmic/MASTER.md) (generated with the `ui-ux-pro-max` skill). To preview locally, open `site/index.html` or run `python3 -m http.server 8000 --directory site`. What each image and audio clip is, and how it was made: [`site/assets/README.md`](site/assets/README.md).

---

## Status

Private beta. The DSP engine, Swift core and driver are covered by automated tests. Live capture and the installed driver were verified once on macOS 27.0.1 (Apple silicon) with 0.3.0-beta.1; the 0.4.0 window, call apps, Intel Macs and macOS 13–15 are **not verified** — see [`docs/HARDWARE_CHECKLIST.md`](docs/HARDWARE_CHECKLIST.md). The app is ad-hoc signed, not notarized, and has no echo cancellation.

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

Then open ClearMic:

1. Allow microphone access when macOS asks.
2. If the virtual microphone is missing, the window explains it and offers **Install…** (admin password, nothing downloaded). Nothing is installed until you press it.
3. Turn ClearMic on, and choose **ClearMic Virtual Mic** as the microphone in Zoom, Meet or Teams (**Show Me How…** lists where). Keep your speakers or headphones as the sound output.

One switch turns it on and off. You choose the microphone and how much noise to remove; **Test My Voice…** plays back before and after. The rest (amount slider, keyboard softening, steady volume, battery saver, bypass, diagnostics, removing the driver) is in Settings.

## Virtual microphone

macOS only lets audio-server plug-in drivers installed in `/Library/Audio/Plug-Ins/HAL` appear as input devices, so *some* driver is the only way to hand enhanced audio to Zoom, Meet, Discord or Teams.

- **ClearMic Virtual Mic** is ClearMic's own driver, source in [`Driver/cmm_virtual_mic.c`](Driver/cmm_virtual_mic.c) (MIT). It publishes one fixed-format device (2 ch, 48 kHz, float32) that loops whatever is written to its output stream straight to its input stream. No third-party download, no GPL code.
- **BlackHole 2ch** is still supported as a *fallback* if you already have it installed; ClearMic prefers its own driver when both are present.
- The driver is embedded inside `ClearMic.app` (`Contents/Resources/ClearMicVirtualMic.driver`). Pressing **Install…** copies it to `/Library/Audio/Plug-Ins/HAL` after the standard macOS admin-password dialog and restarts `coreaudiod`; **Settings › Remove…** takes it out the same way. Nothing is downloaded. Manual alternatives: `Scripts/install-driver.sh` or double-click **Install Virtual Mic.command** in the packaged release folder.
- Details, design and troubleshooting: [`docs/VIRTUAL_MIC.md`](docs/VIRTUAL_MIC.md).

## What ClearMic does with your audio

```
Microphone ──► AUHAL capture ──► resample to 48 kHz ──► DSP engine ──► drift/rate control ──► resample back ──► virtual microphone
                                                          │
                                      HPF → RNNoise → transient suppressor → gate → leveler → limiter → gain / mute / bypass
```

- **RNNoise** (BSD-3, vendored in `Sources/CDSP/rnnoise`) removes stationary noise; it is skipped on quiet frames in Low Power mode.
- **Transient suppressor** (`Sources/CDSP/src/dsp_stages.c`) detects impulsive clicks (typing while you speak) with a fast/slow high-band envelope ratio in three phase-aligned bands and attenuates the high and mid bands by up to 8/12/16/20 dB (Light / Balanced / Strong / Typing) with a 0.5 ms look-ahead. It is what makes the "typing while speaking" case work.
- **Gate** (VAD-driven, hysteresis + hold) and **leveler** (−20 dBFS target, bounded boost) keep quiet background out and the level steady.
- **Bypass** passes audio through with only the safety filtering and zero processing latency.

Measured behaviour, including the numbers behind every claim, is in [`docs/TESTING.md`](docs/TESTING.md) and `logs/quality-metrics.txt`.

### Noise removal choices

| In the app | CLI id | Use | Amount | Click softening | Gate threshold / hold | Leveler |
|---|---|---|---|---|---|---|
| Light | `natural` | keeps some of the room | 0.60 | 8 dB | 0.45 / 220 ms | off |
| Balanced (default) | `balanced` | most calls | 0.85 | 12 dB | 0.40 / 160 ms | on (max +9 dB) |
| Strong | `maximum` | most noise removed | 1.00 | 16 dB | 0.40 / 120 ms | on (max +12 dB) |
| Typing | `teaching` | typing while speaking | 0.95 | 20 dB | 0.40 / 180 ms | on (max +10 dB) |

Low Power is now a battery switch in Settings (the CLI keeps the `low_power` preset); a saved Low Power profile becomes Balanced with that switch on.

Preset values come from one table in C (`Sources/CDSP/src/engine.c`, `kPresets`), exposed through `cm_config_preset()` — the Swift side never duplicates them.

## Project layout

```
Sources/CDSP/          C real-time DSP: engine.c, dsp_stages.c, resampler.c, ring_buffer.c, coreaudio_io.c, rnnoise/ (vendored)
Sources/ClearMicCore/  Swift core (SwiftPM library): settings, device selection, engine controller, WAV, diagnostics, hotkey
Sources/clearmic-dsp/  CLI: info | selftest | process | bench | live
App/ClearMicApp/       SwiftUI app: main window, menu bar, settings, audio test, diagnostics, help
App/Info.plist, App/ClearMic.entitlements
Driver/                ClearMic's own AudioServerPlugIn virtual microphone (C) + host-less test
Tests/CDSPTests/       Engine, ring/resampler, quality tests + WAV fixtures (see PROVENANCE.md)
Tests/ClearMicCoreTests/  Settings, device selection, reconnect, controller, WAV, diagnostics, hotkey
Scripts/               bootstrap, build, test, run, package, diagnose, build-driver, test-driver, install-driver, uninstall-driver, make-icon
docs/                  ARCHITECTURE, CODE_AUDIT, ROADMAP, TESTING, PRIVACY, VIRTUAL_MIC, THIRD_PARTY_NOTICES, HARDWARE_CHECKLIST
site/                  the public website: index.html, styles.css, app.js, assets/ (screenshots, favicon, audio renders)
design-system/         generated design system for the site (MASTER.md, tokens.css/json)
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

`Scripts/test.sh` runs everything that does not need audio hardware or admin rights: the engine tests (`CDSPTests`, including streaming at 44.1/88.2/96 kHz and recovery after a capture stall), the core tests (`ClearMicCoreTests`), the C engine self-test and the host-less driver checks.

Numbers, method, fixtures and what is **not** covered are in [`docs/TESTING.md`](docs/TESTING.md).

## Privacy

Audio is processed only on this Mac. No accounts, no network code in the app, no telemetry, no recordings on disk by default (the in-memory Audio Test is discarded when its window closes; export happens only when you choose a location). Diagnostics contain no audio. Details: [`docs/PRIVACY.md`](docs/PRIVACY.md).

## Known limitations (beta)

- Call apps, macOS 13–15, Intel Macs and a 60-minute soak test are not verified.
- No acoustic echo cancellation (use headphones, or your call app's).
- Ad-hoc signed, not notarized: on another Mac, allow the first launch in System Settings › Privacy & Security.
- Latency is 20.5 ms (984 samples at 48 kHz) for the processed path.
- English only.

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
