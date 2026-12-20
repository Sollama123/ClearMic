# Security Policy

## Supported versions

| Version | Supported |
|---|---|
| 0.3.0-beta.1 | yes (beta, best effort) |

## Reporting a vulnerability

Please report security issues privately: open a GitHub security advisory ("Report a vulnerability")
on the repository, or contact the maintainers directly if advisories are not enabled. Do not file
a public issue for anything that could let another process read microphone audio, escalate
privileges through the virtual microphone driver, or cause audio data to leave the Mac.

Include: ClearMic version, macOS version, reproduction steps, and what you observed. We aim to
acknowledge within 72 hours. This is a volunteer beta project; there is no bounty.

## What matters to us

- **Microphone audio and privacy**: anything that sends audio off the device, writes recordings to
  disk without an explicit user action, or reads files the user did not choose.
- **The virtual microphone driver** (`Driver/cmm_virtual_mic.c`): it runs inside `coreaudiod`.
  Memory-safety bugs, unbounded loops driven by host input, or any privileged action taken from
  inside the driver are treated as high severity. The driver is designed to allocate nothing after
  `Initialize` and to reject out-of-range frame counts (`> 32768`) and unknown objects.
- **The installer scripts** (`Scripts/install-driver.sh`, `Install Virtual Mic.command`):
  privileged operations must be limited to copying the bundle to
  `/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver`, fixing ownership, and restarting
  `coreaudiod`.

## Out of scope / known by design

- The app is not sandboxed and is ad-hoc signed in the beta; installing software from sources you
  do not trust is outside our threat model.
- The mute hotkey uses a global Carbon hotkey (⌃⌥⌘M) with no Accessibility permission; it does not
  observe keystrokes.
- macOS TCC permissions are the system's control, not ours.

## Hardening already in place

- No network code, no telemetry, no analytics SDKs.
- Engine state only becomes "running" after the backend actually started; missing permission or
  devices are separate states.
- The Audio Test auto-mutes ClearMic's output during playback and refuses to play when the system
  output is a virtual device, preventing a feedback loop through the virtual microphone.
- Diagnostics contain no audio; the UI request for microphone access uses a fixed usage string.
