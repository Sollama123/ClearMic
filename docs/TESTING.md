# ClearMic Testing

> Profile names below are the 0.3.0 ones: Natural is now Light, Maximum is Strong, Teaching is Typing. UI notes describe the 0.3.0 window.

Everything on this page was run on the build machine: **macOS 27.0.1, arm64, Xcode 26 toolchain**, on 2026-12-19 (core suite re-run 2026-12-20). Nothing here is projected or copied from another project. Where something could not be run in this environment it says so.

The `logs/*.log` files cited below are the raw output of those runs. They were written on the build machine and are git-ignored (they contain that machine's device names), so a fresh clone re-creates them by running the commands in §1.

## 1. What to run

```bash
Scripts/test.sh             # swift test (both test targets) + C selftest + driver smoke test
swift test --filter CDSPTests            # 37 C engine / resampler / ring / quality tests
swift test --filter ClearMicCoreTests    # 81 Swift core tests
swift test --sanitize=address --filter CDSPTests   # C path under AddressSanitizer
clearmic-dsp selftest       # 13 C self-test checks (release binary)
clearmic-dsp bench          # per-profile real-time factor + DSP time per block
clearmic-dsp live --seconds 3 --record   # real capture → virtual mic graph + in-memory recording (needs devices)
Scripts/test-driver.sh      # 94 host-less checks on ClearMicVirtualMic.driver
Scripts/build.sh --release  # ClearMic.app (needs xcodegen)
Scripts/package.sh          # dist/ folder, ZIP, DMG, checksums
Scripts/diagnose.sh         # environment report (writes logs/diagnose.txt with --save)
```

## 2. Automated results

| Suite | Count | Result | Time | Log |
|---|---|---|---|---|
| `CDSPTests` — `EngineTests` | 16 | 16 pass | 25.5 s | `logs/` (run) |
| `CDSPTests` — `QualityTests` | 9 | 9 pass | 57.1 s | |
| `CDSPTests` — `ResamplerTests` | 6 | 6 pass | 0.1 s | |
| `CDSPTests` — `RingBufferTests` | 6 | 6 pass | 0.0 s | |
| **`CDSPTests` total** | **37** | **37 pass, 0 fail** | 81.7 s | |
| `ClearMicCoreTests` — AppSettings | 11 | 11 pass | | |
| `ClearMicCoreTests` — DeviceSelection | 9 | 9 pass | | |
| `ClearMicCoreTests` — DiagnosticsAndHotKey | 8 | 8 pass | | |
| `ClearMicCoreTests` — EngineController | 20 | 20 pass | | |
| `ClearMicCoreTests` — ReconnectPolicy | 5 | 5 pass | | |
| `ClearMicCoreTests` — WAVCodec | 9 | 9 pass | | |
| `ClearMicCoreTests` — DriverInstall | 8 | 8 pass | | |
| `ClearMicCoreTests` — KeyEventFilter | 4 | 4 pass | | |
| **`ClearMicCoreTests` total** | **81** | **81 pass, 0 fail** | 0.12 s | |
| **Swift tests total** | **118** | **118 pass** | ~82 s | |
| `clearmic-dsp selftest` | 13 | 13 PASS, `SELFTEST PASSED` | < 5 s | `logs/selftest-release.log` |
| `Scripts/test-driver.sh` | 94 | 94 PASS, `ALL DRIVER CHECKS PASSED` | < 5 s | |
| `CDSPTests` under AddressSanitizer | 36 | 36 pass, exit 0 | 299 s | `logs/asan-cdsptests.log` |

`Scripts/test.sh` runs the same commands and prints a summary; CI (`.github/workflows/ci.yml`) runs `swift test`, the C self-test and the driver test on macOS 15, plus the Release app build on macOS 15. The 118-test Swift total, the C self-test (13/13) and the driver checks (94/94) were re-run on 2026-12-20 (Xcode 27.3), including the new muted-recording regression test (`EngineTests.testRecordingKeepsEnhancedSignalWhileMuted`: muted live output < −80 dBFS, enhanced take −15.8 dBFS Maximum / −17.4 dBFS Balanced vs −19.6 dBFS input) and mute-never-persists tests. The AddressSanitizer row is from the 2026-12-19 run, before that test was added.

### C self-test checks (`clearmic-dsp selftest`)

Bypass offline status, bypass preserves length, bypass latency 0, processed latency impulse at 12984, engine create, real-time loop produces audio, no underruns in 3 s simulated loop, no overruns, no non-finite samples, DSP faster than real time (avg 188 µs, max 203 µs per 480-frame block), lock-free atomics, output audible (RMS > −50 dBFS), mute below −60 dBFS (peak −240.0 dBFS after ramp).

### Driver checks (`Scripts/test-driver.sh`)

`Driver/driver_smoke_test.c` dlopens the built `ClearMicVirtualMic.driver` executable through `CFPlugIn`, reads the factory UUID and symbol name from the bundle's Info.plist, instantiates the AudioServerPlugIn interface and drives it with a fake host. 94 checks: bundle/plist factory wiring; `QueryInterface`/`AddRef`/`Release`; `Initialize`; object model (device + both streams); every property's size/data; unknown object/property errors; read-only enforcement; `StartIO`/`StopIO` counting and unbalanced-call rejection; `GetZeroTimeStamp` monotonicity and 16384-frame period; `WillDoIOOperation`; 480-frame bit-exact loopback; consecutive blocks; reading an earlier block back; ring wrap for write and a split read; stale-read silence; wrong stream/operation rejection; restart silence; `CreateDevice`/config-change unsupported.

## 3. Processing quality (synthetic fixtures, measured)

Fixtures are generated locally — see [`../Tests/CDSPTests/Fixtures/PROVENANCE.md`](../Tests/CDSPTests/Fixtures/PROVENANCE.md). Raw output: `logs/quality-metrics.txt`. `QualityTests.swift` asserts on these dB thresholds, not on hashes.

### Typing while speaking (the headline case)

| Profile | Typing prominence during clicks (in 6.2 dB) | Click-band leak reduction | Stage's own contribution | Sibilant band 4–9 kHz shift on clean speech | Speech mid-band dip during clicks |
|---|---|---|---|---|---|
| Natural | 2.4 dB | 7.4 dB | — | −2.6 dB | −0.1 dB |
| Balanced | 1.3 dB | 6.1 dB | 5.4 dB | −0.0 dB | −0.0 dB |
| Maximum | 0.8 dB | 5.5 dB | — | +0.9 dB | −0.0 dB |
| Teaching | 0.4 dB | 7.3 dB | 6.5 dB | −0.7 dB | −0.1 dB |

238 click windows. Prominence = click-window RMS in 2.5–9 kHz minus neighbouring non-click windows: how far keyboard clicks stick out of the speech.

### Noise removal

| Case | Natural | Balanced | Maximum | Teaching | Low Power |
|---|---|---|---|---|---|
| Fan only, overall reduction | 15.4 dB | 30.0 dB | 41.3 dB | — | — |
| Fan only, 60–420 Hz | 14.6 dB | 29.6 dB | 46.7 dB | — | — |
| Keyboard clicks only, overall | — | 35.7 dB | — | 52.3 dB | — |
| Keyboard clicks only, 2.5–9 kHz | — | 37.4 dB | — | 57.9 dB | — |
| Fan under speech, settled pauses (47 windows) | — | 12.1 dB | 27.0 dB | — | — |
| Fan under speech, low band in pauses | — | 11.5 dB | 29.0 dB | — | — |
| Mouse clicks, excess leak reduction | — | 4.4 dB | 3.9 dB | — | — |

### Speech preservation (clean speech in → out, time-aligned by removing the 984-sample latency)

| Profile | Corr(out, in) | Speech band 300–3400 Hz | Sibilant 4–9 kHz | Overall |
|---|---|---|---|---|
| Natural | 0.847 | −1.6 dB | −2.6 dB | −0.8 dB |
| Balanced | 0.779 | +1.0 dB | −0.0 dB | +2.2 dB |
| Maximum | 0.720 | +2.3 dB | +0.9 dB | +3.7 dB |
| Teaching | 0.703 | +1.0 dB | −0.7 dB | +2.5 dB |
| Low Power | 0.797 | −1.8 dB | −3.0 dB | −0.9 dB |

### Bypass

Correlation 0.999566 with input, RMS −19.75 → −19.75 dBFS (−0.01 dB), 8–20 kHz −38.6 → −38.7 dBFS, peak 0.650, latency exactly 0. Bypass is not claimed bit-exact because the resamplers stay in the path (see `CODE_AUDIT.md` C7).

### Latency and clock drift

- Processed latency: **984 samples @ 48 kHz = 20.5 ms** (960 RNNoise + 24 transient look-ahead). Bypass: 0. Low Power when RNNoise is skipped on quiet frames: ~326 samples.
- Resampler: 32-tap windowed sinc, 512 phases, impulse passes at the same sample (zero net delay), 1 kHz sine unity gain.
- Drift: 30 s simulated loopback with ±300…±500 ppm clock mismatch — average applied drift tracks the true ppm within ~5 ppm (assertion: `|avg − ppm| < 80`), ring fill stays above 300 frames, swing ≤ 250 ppm, 0 underruns, 0 overruns. Tested at 44.1 / 48 / 96 kHz.

## 4. Performance (Release, arm64, this machine)

`clearmic-dsp bench` (`logs/bench-release.log`) — 480-frame blocks at 48 kHz, real-time factor and DSP time per block:

| Profile | Real-time factor | DSP avg | DSP max | Underruns | Low-power skips |
|---|---|---|---|---|---|
| Natural | 0.021× | 172 µs | 4626 µs (first block) | 0 | 0 |
| Balanced | 0.019× | 170 µs | 212 µs | 0 | 0 |
| Maximum | 0.019× | 171 µs | 208 µs | 0 | 0 |
| Teaching | 0.019× | 171 µs | 206 µs | 0 | 0 |
| Low Power | 0.017× | 138 µs | 502 µs | 0 | 160 |

A 10 ms block is 10 000 µs; average processing is ~1.7 % of it. The Natural max of 4626 µs is a one-off outlier on the first block of the process (page faults / warm-up); the other profiles' max is ~210 µs. Not a long-run soak — see §6.

### Live capture, DSP and virtual-mic output on this Mac (macOS 27.0.1, arm64)

`clearmic-dsp live --seconds 3 --record` (release, default built-in microphone → ClearMic Virtual Mic, Balanced):

```
input RMS  -51.9 dBFS peak -46.5 | output RMS -64.5 dBFS peak -56.7 | speech 35% | gate closed
frames 301 | capture running yes | last input block 512 frames, last render block 512 | rates 48000→48000
underruns 0 (0 frames) | overruns 0 | nonfinite 0 | ring fill 1226 frames (target 1200) | DSP avg 926 µs max 5361 µs
recording: 144960 frames (3.02 s) | original RMS -47.8 dBFS | processed RMS -70.6 dBFS   → exit 0
```

Ambient room noise only (gate closed → processed output quieter). Earlier, before the fix in `CODE_AUDIT.md` A11, the same command reported `last input block 0 frames, frames 0, recording 0 frames` — live capture was silent. ClearMic.app with the same fix shows **Enhancing**, In −54.9 dBFS live, routed MacBook Air Microphone → ClearMic Virtual Mic.

### Live driver on real `coreaudiod` (macOS 27.0.1, arm64)

Run after the app's first-launch admin prompt installed `ClearMicVirtualMic.driver` (owner `root:wheel`, ad-hoc signed) into `/Library/Audio/Plug-Ins/HAL`:

- `system_profiler SPAudioDataType` → **ClearMic Virtual Mic**: Manufacturer ClearMic, Transport Virtual, 2 in / 2 out, 48 kHz.
- `swift Scripts/live-loopback-check.swift` (ClearMic stopped) → `idle peak 0.0 | tone: samples ~142k rms 0.1450 peak 0.2500` → `LOOPBACK OK`, exit 0. It plays 2 s of 1 kHz stereo sine (amplitude 0.25) into the device's output stream via AVAudioEngine and records the input stream: silence when idle, exact tone peak when playing.
- ClearMic.app dashboard with the driver installed: pill **Enhancing**, routing "MacBook Air Microphone → ClearMic Virtual Mic → virtual mic". Microphone TCC prompt was granted on this Mac; nobody spoke during the capture, so the meters showed −120 dBFS.

## 5. Application and scripts

- `xcodebuild -project ClearMic.xcodeproj -scheme ClearMic -configuration Debug build` → **BUILD SUCCEEDED**; bundle contains `AppIcon.icns`, `Assets.car`, `CFBundleShortVersionString 0.3.0-beta.1`, `NSMicrophoneUsageDescription`, ad-hoc signature with `com.apple.security.device.audio-input`.
- App launched; dashboard window captured with `screencapture -l <windowid>` and inspected: status pill, banners (permission, virtual mic), routing row "Virtual mic not installed", profile picker at Balanced, sliders, toggles. Icon previews (1024, 256) inspected.
- **UI click-through was not done.** Pointer control on the user's session was not used, and the microphone TCC prompt needs the user. First-launch permission prompt, Audio Test playback, Calibration, Settings and menu bar interactions are covered only by their unit-tested logic and by `HARDWARE_CHECKLIST.md` §3–§6.
- Scripts executed in this environment: `build-driver.sh`, `test-driver.sh`, `make-icon.sh`, `build.sh`, `test.sh`, `package.sh`, `diagnose.sh`, `live-loopback-check.swift`. `bootstrap.sh`, `run.sh`, `install-driver.sh`, `uninstall-driver.sh` were written but not run end-to-end here (`install-driver.sh`/`uninstall-driver.sh` duplicate what the app's first-launch admin prompt did).

## 6. Not covered (honest list)

| Item | Why | Where it is tracked |
|---|---|---|
| `coreaudiod` loading `ClearMicVirtualMic.driver` on macOS 13–15 / Intel, 44.1 kHz clients | only macOS 27.0.1 arm64 was tested | `HARDWARE_CHECKLIST.md` §2 |
| Audio through the driver into Zoom / Meet / Discord / Teams | needs a real call | `HARDWARE_CHECKLIST.md` §6 |
| Real speech through the full chain into a call app; USB microphone; sample-rate changes | built-in mic live capture + recording + tone loopback are verified (`live`, `live-loopback-check`); speech-in-call is not | `HARDWARE_CHECKLIST.md` §4, §6, §7 |
| TCC microphone prompt, denial path | needs interactive user | §3 |
| First-launch permission prompt, Settings, Audio Test, Calibration, hotkey, menu bar by hand | pointer control not used | §3–§5 |
| 60-minute call / memory growth / battery | not attempted | §7, `ROADMAP.md` |
| Acoustic echo cancellation | not implemented | `ROADMAP.md` |
| Notarized Developer ID build, clean-Mac install | not attempted | `ROADMAP.md` |

No number on this page was produced by hardware that was not present. If a future run fills in one of these, add the date, macOS version and Mac model next to it.
