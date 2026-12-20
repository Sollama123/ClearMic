#!/bin/bash
# Regenerates the audio test fixtures in Tests/CDSPTests/Fixtures.
# Requires macOS `say` (built-in TTS), ffmpeg (Homebrew) and python3.
# Everything is generated locally; no downloaded audio is used.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Tests/CDSPTests/Fixtures"
mkdir -p "$OUT"
FFMPEG="$(command -v ffmpeg || true)"
if [ -z "$FFMPEG" ] && [ -x /opt/homebrew/bin/ffmpeg ]; then FFMPEG=/opt/homebrew/bin/ffmpeg; fi
if [ -z "$FFMPEG" ]; then echo "ffmpeg not found" >&2; exit 1; fi

echo "Rendering speech with macOS say..."
TMPWAV="$(mktemp -t clearmic-speech).wav"
say -v Samantha -r 165 -o "$TMPWAV" --data-format=LEI16@22050 \
  "This is a ClearMic audio test. Please type on the keyboard while I keep talking, so we can hear how much of the typing is removed. The quick brown fox jumps over the lazy dog. ClearMic should keep my voice natural while the fan in the background stays quiet."
# Level the synthetic voice to about -20 dBFS RMS (a typical call level) so the noise and
# click sources can be mixed at realistic relative levels without clipping.
"$FFMPEG" -y -loglevel error -i "$TMPWAV" -af "volume=-4dB" -ac 1 -ar 48000 -c:a pcm_s16le "$OUT/speech.wav"
rm -f "$TMPWAV"

echo "Synthesising fan noise..."
"$FFMPEG" -y -loglevel error -f lavfi -i "anoisesrc=color=pink:duration=8:sample_rate=48000:amplitude=0.12:seed=7" \
  -af "lowpass=f=420,highpass=f=40,volume=0.9" -ac 1 -c:a pcm_s16le "$OUT/fan.wav"

echo "Synthesising keyboard clicks, mouse clicks and mixed speech..."
python3 "$ROOT/Scripts/gen_synthetic_fixtures.py" "$OUT"

# Small 44.1 kHz and 96 kHz copies exercise the resampler in tests.
"$FFMPEG" -y -loglevel error -i "$OUT/speech.wav" -ar 44100 -ac 1 -c:a pcm_s16le "$OUT/speech_44100.wav"
"$FFMPEG" -y -loglevel error -i "$OUT/speech.wav" -ar 96000 -ac 1 -c:a pcm_s16le "$OUT/speech_96000.wav"
touch "$OUT/.generated-by-make-fixtures"
echo "fixtures regenerated in $OUT"
