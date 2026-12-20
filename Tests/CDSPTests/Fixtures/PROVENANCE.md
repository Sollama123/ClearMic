# Audio Test Fixtures — Provenance

Everything in `Tests/CDSPTests/Fixtures/` is generated locally. No downloaded or third-party
audio, no personal recordings.

## Files

| File | Sample rate | How it is made |
|---|---|---|
| `speech.wav` | 48 kHz mono PCM16 | macOS `say -v Samantha -r 165` reading a test sentence, then `ffmpeg volume=-4dB` so RMS ≈ −19.8 dBFS (speech band 300–3400 Hz ≈ −23.8 dBFS) |
| `fan.wav` | 48 kHz mono PCM16 | `ffmpeg` `anoisesrc=color=pink:amplitude=0.12:seed=7`, filtered low-pass 420 Hz / high-pass 40 Hz |
| `clicks.wav` | 48 kHz mono PCM16 | `Scripts/gen_synthetic_fixtures.py` (`random.seed(42)`): ~5 key presses/s; each a 12 ms decaying resonant burst (τ 1.3 ms, 2.6 kHz + 5.2 kHz tones + broadband noise, peak ≈ 0.45) with a softer release 45 ms later |
| `speech_with_typing.wav` | 48 kHz mono PCM16 | `speech.wav + clicks.wav` sample-by-sample |
| `speech_with_mouse.wav` | 48 kHz mono PCM16 | `speech.wav +` synthetic mouse clicks (three 1.8 kHz-damped ticks at 0.8 s, 2.1 s, 3.4 s, τ 0.8 ms, peak ≈ 0.45) |
| `speech_with_fan.wav` | 48 kHz mono PCM16 | `speech.wav + 0.9 × fan.wav` (tiled) |
| `speech_44100.wav`, `speech_96000.wav` | 44.1 / 96 kHz mono PCM16 | `ffmpeg -ar` resamples of `speech.wav`, used by resampler tests |

## Regenerating

```bash
Scripts/make-fixtures.sh      # needs macOS `say`, ffmpeg (Homebrew) and python3
```

`make-fixtures.sh` writes `.generated-by-make-fixtures` into the folder (marker file). The Python
click/mouse generator is deterministic (seed 42); `say` and `ffmpeg` output can differ slightly
across OS/tool versions, so regenerated fixtures may not be byte-identical to the committed ones.
Quality assertions in `QualityTests.swift` are thresholds on dB metrics, not on hashes.

## Test-side definitions (for reading the numbers in `docs/TESTING.md`)

- **Speech band**: 300–3400 Hz. **Sibilant band**: 4–9 kHz. **Click band**: 2.5–9 kHz.
  **Fan band**: 60–420 Hz.
- **Click windows**: 20 ms windows centred on the synthetic key-down times (238 windows over the
  fixture). **Prominence**: click-window RMS in the click band minus the RMS of neighbouring
  non-click windows (how far clicks stick out of the speech), separately for input and output.
- **Leakage / excess**: RMS in click windows of `processed(mix) − processed(speech)` — how much
  click energy is left in the output after the DSP.
- **Settled pauses**: 20 ms windows where the clean speech is below −45 dBFS RMS *and* the
  previous 100 ms were quiet as well, used to measure the noise floor under speech.
- **Aligned output**: `OfflineProcessor.processAligned` removes the fixed 984-sample processing
  latency so processed and clean signals are time-aligned for correlation.
