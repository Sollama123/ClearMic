# ClearMic Hardware Checklist

Nothing on this list could be executed in the build environment (no BlackHole, no admin install,
no interactive microphone permission, pointer control not used). Run it on your Mac and record the
result next to each line. Every item states the expected outcome so a failure is obvious.

Legend: ☐ pass / fail / blocked — fill in, attach Diagnostics text on failure.

## 0. Environment

| | |
|---|---|
| Mac model / chip | |
| macOS version | |
| Microphone(s) used | |
| Virtual mic used | ☐ ClearMic Virtual Mic ☐ BlackHole 2ch |
| ClearMic build | `Scripts/build.sh --release` / packaged ZIP (version from Diagnostics) |

## 1. Build and automated checks

- ☐ `Scripts/bootstrap.sh` completes; prints tool versions; generates icon + Xcode project.
- ☐ `Scripts/test.sh` — expected: `CDSPTests` 36/36 pass, `ClearMicCoreTests` 80/80 pass, C
  `SELFTEST PASSED`, driver `ALL DRIVER CHECKS PASSED` (94 checks).
- ☐ `Scripts/build.sh --release` — expected: `ClearMic.app` under
  `build/DerivedData/Build/Products/Release/`.
- ☐ `clearmic-dsp bench` (release) — record avg/max µs per 480-frame block and real-time factor.

## 2. Virtual microphone driver install (one-time, admin)

> Done on this Mac (macOS 27.0.1 arm64) through the app's first-launch admin prompt: `system_profiler`
> lists ClearMic Virtual Mic and `swift Scripts/live-loopback-check.swift` printed `LOOPBACK OK`.
> Still to repeat on other macOS versions / Intel Macs, and for the uninstall/reinstall line.

- ☐ Fresh launch with the driver absent: ClearMic shows the macOS admin dialog
  ("ClearMic wants to install its own virtual microphone driver…"); entering the password copies
  the bundled driver, restarts `coreaudiod`, the banner clears and the dashboard starts (or shows
  "Enhancing"). Cancelling it shows the banner with **Install Virtual Microphone…** / **How…** /
  **Check Again** and changes nothing.
- ☐ `Scripts/install-driver.sh` (or double-click **Install Virtual Mic.command**) — same result by
  hand; prompts, asks for admin password, prints "Installed: /Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver".
- ☐ `ls -la /Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver/Contents/MacOS/` shows
  `ClearMicVirtualMic`, owner `root:wheel`.
- ☐ `system_profiler SPAudioDataType` (or `clearmic-dsp info`) lists **ClearMic Virtual Mic**
  (transport Virtual, 48 kHz, 2 ch in / 2 ch out). **If missing**: run
  `log show --last 2m --predicate 'process == "coreaudiod"' | grep -i clearmic` and attach output.
- ☐ System Settings › Sound › Input shows "ClearMic Virtual Mic" (and it is not selected as the
  system input by default, which is fine).
- ☐ `swift Scripts/live-loopback-check.swift` (with ClearMic stopped) prints `LOOPBACK OK`
  (idle peak 0.0, tone peak 0.250, exit 0).
- ☐ Reboot → the device is still listed (persisted across restart).
- ☐ `Scripts/uninstall-driver.sh` removes it and `system_profiler` no longer lists it; reinstall.

## 3. First run

- ☐ Launch `ClearMic.app` on a fresh preferences domain (`defaults delete com.clearmic.ClearMic`
  to reset). **No setup wizard appears** — the dashboard is shown immediately.
- ☐ If microphone access was never decided, macOS shows its TCC prompt with the
  `NSMicrophoneUsageDescription` text right away; choosing Allow starts the engine.
- ☐ If the driver is installed, the routing row reads "ClearMic Virtual Mic → virtual mic" and
  the engine starts; if not, the banner says the virtual microphone is not installed yet with
  **How…** / **Check Again** buttons (no blocking sheet).
- ☐ Deny path: deny in the TCC prompt → banner offers "Open System Settings"; Start shows
  "Needs permission", never "Enhancing".
- ☐ Dashboard: status pill "Enhancing", glyph in menu bar is the waveform, hotkey ⌃⌥⌘M toggles
  Mute (pill "Muted", menu bar mic.slash) — also from another app in front.

## 4. Live behaviour (Dashboard)

- ☐ Speak: Input/Output meters move, scope shows both traces, Speech % rises above ~70 % while
  talking and falls in pauses. Gate chip reads "open" while speaking.
- ☐ Type on the keyboard while talking: "Clicks cut" chip spikes during keystrokes; clicking sound
  in the output is clearly reduced (compare with Bypass on). Sibilants ("s", "sh", "t") stay crisp.
- ☐ Mouse/trackpad clicks: reduced, not removed entirely (expected 3–4 dB at the click band).
- ☐ Switch profiles Natural → Balanced → Maximum → Teaching: "Isolation strength" changes
  (0.60 / 0.85 / 1.00 / 0.95); fan/background noise audibly decreases in that order; Teaching keeps
  typing quietest. Move the slider → "customised" appears; Reset restores the preset.
- ☐ Toggles: Leveler off → output level fluctuates more; Bypass on → typing fully audible again,
  latency unchanged; Low Power on → "Low-power skips" counter in Diagnostics grows in silence.
- ☐ Output gain ±12 dB works without clipping (peak meter below 0 dBFS, clip light off).
- ☐ Mute: output drops to silence; unmute restores with a ramp (no click).
- ☐ Microphone picker: switch to another input (USB mic) while stopped; Start uses it; the
  selected UID persists after relaunch (check Diagnostics "Microphone" line).

## 5. Audio Test, Calibration, Diagnostics

- ☐ Audio Test: Record 8 s of speech + typing (button disabled when not running); progress runs;
  then Play Original / Play Enhanced are audible; ClearMic's live output is muted during playback
  (status shows Muted); system output must not be a virtual device (check warning text).
- ☐ Export Enhanced… writes a WAV only after choosing a location; it plays in QuickTime.
- ☐ Closing the Audio Test discards the recording (reopen: no result shown) and unmutes.
- ☐ Calibration: Start 3-second check → after ~3 s a headline + advice appear; Apply adjusts
  Output Gain by the stated amount.
- ☐ Diagnostics: Refresh updates counters; frames processed increases while running; Underruns 0,
  Overruns 0 over a 5-minute session; Ring fill around 1200 frames; "Lock-free atomics: yes";
  Copy puts the report on the clipboard; Save writes the chosen file; no audio content inside.
- ☐ Settings window (⌘, isn't bound; use the button): Launch at login toggles and reflects in
  System Settings › General › Login Items; reduce meter refresh lowers UI update rate; test length
  picker persists.

## 6. Routing into call apps (choose **ClearMic Virtual Mic** as microphone in each)

- ☐ **Zoom** — Settings › Audio › Microphone; join a test meeting; the other side / Zoom's own
  test audio confirms your voice is processed; typing while talking is reduced.
- ☐ **Google Meet** (Chrome/Safari) — Settings › Audio › Microphone; join a test meeting.
- ☐ **Discord** — Voice & Video › Input Device; mic test.
- ☐ **Microsoft Teams** — Devices › Microphone; make a test call.
- ☐ Call app keeps up when ClearMic stops and starts mid-call (device disappears/reappears): the
  app either keeps the device or reselects it; ClearMic recovers on Start.
- ☐ BlackHole 2ch fallback: uninstall ClearMic Virtual Mic, install/keep BlackHole 2ch; ClearMic
  selects "BlackHole 2ch → virtual mic" (Diagnostics "Virtual output"), same call works.
- ☐ Both installed: ClearMic chooses ClearMic Virtual Mic (own driver preferred).

## 7. Robustness

- ☐ Unplug the selected USB microphone mid-call: ClearMic shows "Microphone missing"/waiting
  banner, reconnect loop attempts are visible in Diagnostics; replug → auto-recovers to Enhancing
  (within ~8 s).
- ☐ Change the mic's sample rate in Audio MIDI Setup (44.1 ↔ 48 kHz) while running: engine
  restarts, state returns to Enhancing, no crash.
- ☐ Sleep the Mac mid-call and wake: ClearMic resumes; if the mic vanished, it restarts when it
  is back.
- ☐ Quit ClearMic mid-call: the virtual device remains listed (it is a system driver), the call
  app gets silence instead of glitching audio; relaunch works.
- ☐ 60-minute call: no dropouts heard, Diagnostics shows 0 underruns/overruns, memory stable
  (Activity Monitor).
- ☐ CPU: Activity Monitor shows well under 5 % CPU on Apple Silicon in Balanced; Low Power lower.

## 8. Package

- ☐ `Scripts/package.sh` produces `dist/ClearMic-0.3.0-beta.1/`, `.zip`, `.dmg`; checksums print.
- ☐ On a second Mac: unzip, right-click ClearMic.app → Open (Gatekeeper), run **Install Virtual
  Mic.command** from the folder, verify as in §2–§6.

## Sign-off

| Item | Result | Notes |
|---|---|---|
| Date / macOS / Mac | | |
| §1 build + tests | | |
| §2 driver in coreaudiod | | |
| §3 first run + permission | | |
| §4 live dashboard | | |
| §5 test/calibration/diagnostics | | |
| §6 call apps | | Which apps: |
| §7 robustness | | |
| §8 package | | |
