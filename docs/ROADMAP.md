# ClearMic Roadmap

## 0.3.0-beta.1 (this release) — what is in the box

- C real-time DSP: RNNoise + VAD-mixed wet/dry, three-band transient suppressor (typing while
  speaking), gate, leveler, limiter, mute/bypass, output gain; five profiles from one C preset
  table; windowed-sinc resampler and drift controller; AUHAL capture/playback in C.
- Swift core with a tested lifecycle controller (start/stop races, reconnect with bounded backoff,
  wake, device changes, hot-apply), settings, device selection, calibration advisor, diagnostics,
  WAV codec, hotkey, launch-at-login.
- SwiftUI app: dashboard with meters/scope, menu bar item, settings, zero-step first launch (dashboard opens, system mic prompt fires automatically), in-memory
  audio test, calibration, diagnostics, virtual-microphone help.
- **ClearMic Virtual Mic**: our own MIT virtual microphone driver (AudioServerPlugIn), host-less
  tested, plus optional BlackHole 2ch fallback.
- Scripts (bootstrap/build/test/run/package/diagnose/driver/icon/fixtures), CI workflow, docs,
  original icon, 104 Swift tests + 94 driver checks + 13 C self-test checks.

## 0.3.0 final — harden what exists (before calling it stable)

Priority order:

1. **Hardware verification on real Macs** — run `docs/HARDWARE_CHECKLIST.md` on Apple Silicon and
   Intel, macOS 13/14/15+: load ClearMic Virtual Mic through `coreaudiod`, verify it appears in
   Zoom, Google Meet, Discord, Microsoft Teams (join a test meeting in each), talk-and-type
   sessions, long 60-minute call, sleep/wake, unplug/replug the microphone mid-call.
2. **Driver signing** — Developer ID + hardened runtime for `ClearMicVirtualMic.driver`, notarize
   app and driver, test a clean install without Gatekeeper overrides.
3. **Permission click-through** — verify the TCC prompt text, denial → System Settings
   flow, the Audio Test playback/auto-mute, Calibration session, Settings toggles, hotkey toggle
   from a real pointer session.
4. **Accessibility pass** — VoiceOver labels/hints for every control, full keyboard navigation of
   dashboard and sheets, contrast check, Dynamic Type sized fixed widths reviewed.
5. **Latency and energy measurements** — acoustic loopback latency (driver + engine), CPU/battery
   on a 60-minute call in each profile (Low Power target ≤ 1 % CPU on Apple Silicon).
6. **Long-session soak** — 2 h loopback, RSS growth, underrun/overrun counters in Diagnostics.

## 0.4 — make the driver optional

- **Core Audio process taps / tap-backed aggregate devices** (macOS 14.4+): evaluate whether a
  public aggregate device backed by a tap can expose ClearMic's output to Zoom/Meet/Teams without
  any HAL driver. Needs System Audio Recording permission and testing across call apps. If it
  works, offer it as a driver-free mode on macOS 14.4+ while keeping ClearMic Virtual Mic for 13.x
  and for users who prefer a plain input device. Not attempted in 0.3.0: unverified feasibility.
- **Multi-channel / format negotiation** in the driver (44.1 kHz, channel counts) if call apps
  ask for it.

## 0.5 — voice quality and features

- Acoustic echo cancellation (or documented reliance on the call app's AEC + headphones).
- Look-ahead limiter; optional de-esser; per-profile wet/dry control in the UI.
- Sibilant-preserving transient tuning driven by real recordings (with user-supplied data only).
- "Listen to yourself" live monitor toggle (routes processed audio to default output only while
  pressed, automatically muted otherwise).
- Per-app quick setup cards (Zoom/Meet/Discord/Teams) with screenshots, localized.

## Later / ideas (not committed)

- Localization (de, es, fr, ja, pt, zh); text-size/contrast preferences for teaching use.
- App Intents / Shortcuts ("Start ClearMic", "Mute for 5 minutes"); configurable hotkey recording.
- Sandbox the app (requires a different audio story), App Store distribution feasibility.
- Process-tap-based "mute other apps while I talk" (opt-in; privacy-sensitive; only if it can be
  done without capturing meeting audio to disk).
- Metrics dashboard over time (local only, opt-in, no telemetry).

## Explicit non-goals

- Cloud processing, accounts, telemetry, voice cloning, transcription, recording to disk by default.
- Kernel extensions.
- Speech enhancement models that require network or large downloads.
