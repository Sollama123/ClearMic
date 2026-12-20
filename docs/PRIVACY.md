# ClearMic Privacy

ClearMic is a local-only microphone enhancer. This document states exactly what it does with data.

## What ClearMic processes

- **Microphone audio** — captured only while the engine is running (you pressed **Start** or the
  app starts, after you grant microphone access in the system prompt). It is processed in memory, sent to the
  virtual microphone you selected, and never written to disk by the processing path.
- **Audio Test recordings** — held only in RAM (the engine's fixed 20-second recording ring) while
  the Audio Test sheet is open. They are discarded when the sheet closes or the engine stops.
  They are written to a file **only** if you click *Export Original…* / *Export Enhanced…* and
  choose a location in the system save panel.
- **Scope waveform and level meters** — the last ~720 samples / current RMS values, in memory for
  the UI only.

## What ClearMic stores on disk

Only user preferences in the app's own `UserDefaults` domain (`com.clearmic.ClearMic`):

| Key | Meaning |
|---|---|
| `clearmic.microphoneUID` | UID of the microphone you selected |
| `clearmic.profile` | selected profile (`natural`, `balanced`, `maximum`, `teaching`, `low_power`) |
| `clearmic.isolationStrength`, `clearmic.isolationCustomized` | slider value + whether it differs from the profile |
| `clearmic.levelerEnabled`, `clearmic.transientSuppression`, `clearmic.lowPower` | processing switches |
| `clearmic.outputGainDb` | output gain in dB |
| `clearmic.bypass`, `clearmic.muted` | bypass and mute state |
| `clearmic.hotkeyEnabled` | whether ⌃⌥⌘M mute hotkey is active |
| `clearmic.testRecordingSeconds` | 3–20 s test length |
| `clearmic.meterRefreshReduced` | low-refresh meters flag |
| `clearmic.driverAutoInstallOffered` | set once after the first-launch admin prompt, so cancelling it is not re-asked every launch (the dashboard button still installs) |

Nothing else is written: no logs, no audio, no database, no cookies, no caches. Uninstalling =
delete the app, optionally `defaults delete com.clearmic.ClearMic`, and run
`Scripts/uninstall-driver.sh` if you installed the virtual microphone driver.

## Network

- ClearMic.app makes **no network requests**. It does not import or link `Network`, `URLSession`,
  `NWConnection`, WebKit, or any analytics SDK. There is no update checker, no crash reporter, no
  telemetry.
- Earlier builds had an "Install BlackHole…" button that opened a web page in your browser. It was
  removed; ClearMic's virtual microphone ships with the project.
- The virtual microphone driver (`Driver/`) is a local Core Audio plug-in; it has no socket or
  network code (it does not declare `AudioServerPlugIn_Network` in its Info.plist).

## Diagnostics

The in-app **Diagnostics** text (copy/save only when you click) contains: app version, engine
version, RNNoise model id, macOS version and CPU architecture, controller state, names and UIDs of
local audio devices, your processing settings, and live counters (levels in dBFS, frame counts,
underruns, timing, recent app events such as "Start requested"). It contains **no audio**, no
speech content, no file paths, no user name, no serial numbers.

## Permissions

| Permission | When | Why |
|---|---|---|
| Microphone (TCC) | First launch (system prompt) or Allow Microphone | To read the microphone. Declared in `NSMicrophoneUsageDescription`. |
| Admin password (macOS administrator dialog) | First launch when the virtual microphone is missing (once; or when you press **Install Virtual Microphone…** / run `Scripts/install-driver.sh`) | Copy the driver bundled inside the app to `/Library/Audio/Plug-Ins/HAL`, `chown root:wheel`, `chmod go-w`, restart `coreaudiod`. Nothing is downloaded; the password goes only to macOS's own authorization dialog, never to ClearMic. |
| Launch at login | Only if you switch it on | `SMAppService.mainApp` registration (macOS 13+). |

No Accessibility permission, no Screen Recording, no Input Monitoring, no event taps: the mute
hotkey uses Carbon `RegisterEventHotKey`, which only receives the one registered combination.

## Third parties

None at runtime. Audio never goes to a server, a model provider, or any third party. RNNoise is
vendored source compiled into the app (see `THIRD_PARTY_NOTICES.md`). The virtual microphone driver
is ClearMic's own code. BlackHole 2ch is not bundled or downloaded; if you already installed it,
ClearMic may use it as a fallback device.
