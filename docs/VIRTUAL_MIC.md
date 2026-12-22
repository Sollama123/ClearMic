# ClearMic Virtual Mic — our own virtual microphone driver

ClearMic needs a virtual audio device so call apps (Zoom, Google Meet, Discord, Microsoft Teams, …) can select the enhanced voice as their microphone. macOS only exposes such a device if an **audio server plug-in** (`.driver` bundle, `AudioServerPlugIn` API) is installed in `/Library/Audio/Plug-Ins/HAL`. There is no per-user, no-install way to do this.

Instead of pointing people at a third-party download, ClearMic ships **its own driver**:

| | |
|---|---|
| Source | [`Driver/cmm_virtual_mic.c`](../Driver/cmm_virtual_mic.c) — one C file, written from scratch against `<CoreAudio/AudioServerPlugIn.h>` |
| License | MIT, same as ClearMic. No GPL code, no code copied from BlackHole or any other driver |
| Bundle | `ClearMicVirtualMic.driver` (`CFBundleIdentifier com.clearmic.driver.ClearMicVirtualMic`, factory UUID `6B1C0A52-3F5E-4C1E-9E0B-C1EA4D1C0001`, factory `ClearMicVirtualMic_Create`) |
| Device | **ClearMic Virtual Mic**, UID `ClearMicVirtualMic_UID`, transport type *Virtual*, 2 channels, 48 kHz, float32 interleaved PCM, fixed format, no controls |
| Test | `Scripts/test-driver.sh` — 94 host-less checks (`Driver/driver_smoke_test.c`) |

## How it works

- Two streams: an **input stream** (device → apps, what Zoom records) and an **output stream** (apps → device, what ClearMic's playback unit writes).
- A 65 536-frame interleaved stereo ring buffer is indexed by **device sample time** (`sampleTime mod 65536`). `DoIOOperation(WriteMix)` copies the host's output mix into the ring at `mOutputTime.mSampleTime`; `DoIOOperation(ReadInput)` copies from the ring at `mInputTime.mSampleTime`. That is a loopback cable in software.
- `ReadInput` returns **silence** when nothing has been written for that part of the timeline (writer absent, stopped, or more than one ring behind), so old audio is never looped forever.
- Timing (`GetZeroTimeStamp`): the device is clockless and follows the host clock. Zero time stamps are spaced `kZeroTimeStampPeriod = 16384` frames apart (the HAL requires ≥ 10923); host time advances by `hostTicksPerFrame × 16384`, with `hostTicksPerFrame = mach_timebase ticks per second / 48000`. A fresh timeline is anchored on the first `StartIO`.
- `WillDoIOOperation` handles only `ReadInput` and `WriteMix`, both in place. The HAL performs any format conversion between the stream's native interleaved float32 format and its canonical format, exactly as it does for hardware devices.
- Reference counting through `QueryInterface`/`AddRef`/`Release` for `IUnknown` and `kAudioServerPlugInDriverInterfaceUUID`; `Initialize` stores the host interface and computes ticks-per-frame; `StartIO`/`StopIO` count clients, reset the ring when the first client starts and the last one stops, and reject unbalanced calls.
- Real-time rules: `DoIOOperation` and `GetZeroTimeStamp` do no allocation, no I/O, no HAL calls. A small mutex guards the timestamp fields and the write watermark; the data copy itself is two `memcpy`s outside the lock (write) / under a short lock (read path checks the watermark, then copies).

## Installing and removing

```bash
Scripts/install-driver.sh     # builds the driver, copies it to /Library/Audio/Plug-Ins/HAL, restarts coreaudiod
Scripts/uninstall-driver.sh   # removes it again, restarts coreaudiod
```

Both prompt before doing anything and use `sudo` only for the copy, `chown root:wheel`, `chmod go-w`, and `killall coreaudiod`. `--yes` skips the prompt. In the packaged release folder the same steps are double-clickable scripts: **Install Virtual Mic.command** and **Uninstall Virtual Mic.command**.

- ClearMic.app never downloads anything. The driver is embedded in the app bundle
  (`Contents/Resources/ClearMicVirtualMic.driver`, added by `Scripts/build.sh`). When you press **Install…** —
  or whenever the device is missing and the app has not offered before — it copies the driver into
  `/Library/Audio/Plug-Ins/HAL`, `chown root:wheel`, `chmod go-w` and `killall coreaudiod` through
  the standard macOS administrator dialog (`osascript -e 'do shell script … with administrator
  privileges with prompt "…"'`), then waits for **ClearMic Virtual Mic** to appear and starts.
  Cancelling the dialog leaves everything untouched; the dashboard banner then offers **Install
  Virtual Microphone…**, **How…** and **Check Again**.
- BlackHole 2ch keeps working as a fallback if it is already installed; ClearMic prefers its own driver when both exist (`DeviceSelection.virtualOutput`).
- Uninstalling is `sudo rm -rf` of one directory plus a `coreaudiod` restart; there are no launch agents, daemons, kernel extensions, or receipts.

## What is verified, and what is not

**Verified here (no admin rights needed):**
- `clang -bundle` builds a universal (arm64 + x86_64) bundle; ad-hoc `codesign` succeeds; the plist factory/type UUIDs match the exported factory symbol.
- `Driver/driver_smoke_test.c` loads the bundled executable with CFPlugIn, reads the factory UUID and symbol name from the bundle's Info.plist, instantiates the interface and drives the full vtable with a fake host: object model, every property's size/data (plug-in, device, both streams, unknown object/property errors, read-only enforcement), `StartIO`/`StopIO` counting, `GetZeroTimeStamp` monotonicity and period, `WillDoIOOperation`, 480-frame bit-exact loopback, consecutive blocks, reading an earlier block back, ring wrap-around for both write and a split read, stale-read silence, wrong stream/operation rejection, restart silence.

**Verified on a real Mac (macOS 27.0.1, arm64; driver installed from the app's first-launch admin prompt):**
- `coreaudiod` loaded the ad-hoc-signed bundle from `/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver` (owner `root:wheel`) without any signing complaint.
- `system_profiler SPAudioDataType` lists **ClearMic Virtual Mic**: Manufacturer ClearMic, Transport Virtual, 2 input / 2 output channels, 48 kHz.
- `swift Scripts/live-loopback-check.swift` (AVAudioEngine on the real HAL, both streams on ClearMic Virtual Mic): idle → peak 0.0000 (silence, stale-read guard working); 2 s of 1 kHz stereo sine at amplitude 0.25 played into its output stream while recording its input stream → peak 0.2500, RMS 0.1450 over the 2.6 s window (≈ 0.1768 steady-state), `LOOPBACK OK`, exit 0.
- ClearMic.app with the driver present: dashboard pill **Enhancing**, routing "MacBook Air Microphone → ClearMic Virtual Mic → virtual mic", 48000 Hz → 48000 Hz.

**Not verified yet:**
- Recording from ClearMic Virtual Mic inside Zoom / Google Meet / Discord / Microsoft Teams (see `HARDWARE_CHECKLIST.md` §6).
- macOS 13–15 and Intel Macs (loaded only on macOS 27.0.1 arm64 so far).
- Clients opening the device at 44.1 / 96 kHz (the HAL converts; our loopback ring is 48 kHz).
- Real speech through the full chain (the loopback test used a tone; the live dashboard showed `−120 dBFS` because nobody was speaking during the capture).

Track these in [`HARDWARE_CHECKLIST.md`](HARDWARE_CHECKLIST.md). If the driver fails to load, ClearMic still works with BlackHole 2ch.

## Uninstall / cleanup checklist

1. `Scripts/uninstall-driver.sh` (or Uninstall Virtual Mic.command).
2. Drag `ClearMic.app` to the Trash.
3. Optionally remove `~/Library/Preferences/com.clearmic.ClearMic.plist` (settings) — ClearMic writes nothing else outside its sandbox-free preferences and the app bundle.
   The one-time flag `clearmic.driverAutoInstallOffered` lives in that plist (it stops the automatic admin prompt from reappearing after you cancel it; the dashboard button still works).
