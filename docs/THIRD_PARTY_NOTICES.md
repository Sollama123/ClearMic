# Third-Party Notices

ClearMic 0.3.0-beta.1 is MIT-licensed (see [`../LICENSE`](../LICENSE)). It includes the following
third-party code in source form; nothing else.

## RNNoise (vendored)

- **Project**: xiph/rnnoise — https://github.com/xiph/rnnoise
- **Version**: tag `v0.2`, commit `904a876dce1f9ab8860c0a5000ed151f9f6eef58`
- **Location in this repository**: `Sources/CDSP/rnnoise/` (only the subset needed to build the
  denoiser; the `x86` SIMD directory is excluded from the build via `Package.swift`; a minimal
  `os_support.h` was added for the build)
- **Model data**: the trained weights published with the same release
  (`rnnoise_data.c` / `rnnoise_data.h`, `MODEL_VERSION` = `0b50c45`, SHA-256 of the upstream
  `rnnoise_data-0b50c45` archive: `4ac81c5c0884ec4bd5907026aaae16209b7b76cd9d7f71af582094a2f98f4b43`)
- **License**: BSD-3-Clause. Copyright notices from `Sources/CDSP/rnnoise/COPYING`:

```
Copyright (c) 2007-2017, 2024 Jean-Marc Valin
Copyright (c) 2023 Amazon
Copyright (c) 2017, Mozilla
Copyright (c) 2005-2017, Xiph.Org Foundation
Copyright (c) 2003-2004, Mark Borgerding

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

- Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of the Xiph.Org Foundation nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION
OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

- **kiss_fft** (Mark Borgerding's FFT, BSD-3-Clause) is part of RNNoise and is covered by the same
  notice and `COPYING` file.
- **Modifications** by ClearMic: none to RNNoise's DSP code. The build compiles a subset of its
  files and adds `os_support.h` (four lines of portability definitions) so it builds with SwiftPM.

## ClearMic Virtual Mic driver

`Driver/cmm_virtual_mic.c`, `Driver/ClearMicVirtualMic-Info.plist` and `Driver/driver_smoke_test.c`
are original ClearMic code (MIT). They implement Apple's public `AudioServerPlugIn` interface
(`<CoreAudio/AudioServerPlugIn.h>`). No code from BlackHole, Loopback, Soundflower or Apple's
sample drivers is included.

## BlackHole (not bundled, not required)

ClearMic can use an already-installed **BlackHole 2ch** by Existential Audio as a *fallback*
virtual output if its own driver is not installed. BlackHole is **not** distributed with ClearMic,
not downloaded by ClearMic, and not required. BlackHole is GPL-3.0-licensed; ClearMic's own driver
exists precisely so this dependency is optional.

## System frameworks

AudioToolbox, AudioUnit, CoreAudio, CoreFoundation, AVFoundation, AppKit, Carbon, Combine, SwiftUI,
ServiceManagement — Apple platform frameworks, not redistributed.

## Test fixtures

No third-party audio. `Tests/CDSPTests/Fixtures/*.wav` are generated locally by
`Scripts/make-fixtures.sh` using macOS `say`, `ffmpeg`'s synthetic noise generator and
`Scripts/gen_synthetic_fixtures.py` — see `Fixtures/PROVENANCE.md`.
