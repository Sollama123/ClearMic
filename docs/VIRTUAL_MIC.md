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

- ClearMic.app itself **never** downloads, installs, or asks for admin rights. It only looks for the device and reports honestly when it is missing ("Virtual microphone not installed").
- BlackHole 2ch keeps working as a fallback if it is already installed; ClearMic prefers its own driver when both exist (`DeviceSelection.virtualOutput`).
- Uninstalling is `sudo rm -rf` of one directory plus a `coreaudiod` restart; there are no launch agents, daemons, kernel extensions, or receipts.

## What is verified, and what is not

**Verified here (no admin rights needed):**
- `clang -bundle` builds a universal (arm64 + x86_64) bundle; ad-hoc `codesign` succeeds; the plist factory/type UUIDs match the exported factory symbol.
- `Driver/driver_smoke_test.c` loads the bundled executable with CFPlugIn, reads the factory UUID and symbol name from the bundle's Info.plist, instantiates the interface and drives the full vtable with a fake host: object model, every property's size/data (plug-in, device, both streams, unknown object/property errors, read-only enforcement), `StartIO`/`StopIO` counting, `GetZeroTimeStamp` monotonicity and period, `WillDoIOOperation`, 480-frame bit-exact loopback, consecutive blocks, reading an earlier block back, ring wrap-around for both write and a split read, stale-read silence, wrong stream/operation rejection, restart silence.

**Not verified here (needs your Mac + admin password):**
- That `coreaudiod` loads the ad-hoc-signed bundle on macOS 13–27 (the host has stricter code-signing expectations than CFPlugIn in a user process). If `log stream --predicate 'process == "coreaudiod"'` shows a load failure, re-sign with a Developer ID or check the bundle's ownership/permissions (`root:wheel`, `go-w`).
- That a fresh `coreaudiod` publishes **ClearMic Virtual Mic** to HAL clients (`clearmic-dsp info` or `system_profiler SPAudioDataType` should list it).
- Actual audio through the driver into Zoom/Meet/Discord/Teams, latency, and behaviour under sample-rate mismatches (a call app opening the device at 44.1 kHz forces the HAL to convert; our ring is at 48 kHz — ClearMic's own engine resamples to the device rate, which is 48 kHz).

Track these in [`HARDWARE_CHECKLIST.md`](HARDWARE_CHECKLIST.md). If the driver fails to load, ClearMic still works with BlackHole 2ch.

## Uninstall / cleanup checklist

1. `Scripts/uninstall-driver.sh` (or Uninstall Virtual Mic.command).
2. Drag `ClearMic.app` to the Trash.
3. Optionally remove `~/Library/Preferences/com.clearmic.ClearMic.plist` (settings) — ClearMic writes nothing else outside its sandbox-free preferences and the app bundle.
