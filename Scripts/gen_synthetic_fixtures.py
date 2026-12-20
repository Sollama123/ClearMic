#!/usr/bin/env python3
"""Synthesises deterministic keyboard clicks, mouse clicks and mixes of them with speech.wav.

Usage: gen_synthetic_fixtures.py <fixtures-dir>
Every source is synthetic; random.seed(42) makes clicks.wav reproducible byte for byte.
"""
import math
import os
import random
import struct
import sys
import wave

RATE = 48000
out = sys.argv[1]
random.seed(42)


def read(name):
    with wave.open(os.path.join(out, name), "rb") as w:
        assert w.getframerate() == RATE and w.getnchannels() == 1
        frames = w.readframes(w.getnframes())
        return [v / 32768.0 for (v,) in struct.iter_unpack("<h", frames)]


def write(name, samples):
    with wave.open(os.path.join(out, name), "w") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", max(-32767, min(32767, int(s * 32767)))) for s in samples))


def keyboard(duration, clicks_per_sec=5.0, amp=0.45):
    """Mechanical-keyboard-like clicks: a ~12 ms decaying resonant burst (tau 1.3 ms)
    dominated by 2.6/5.2 kHz resonances plus broadband noise, with a softer release
    45 ms after each key-down. Peak amplitude ~0.45, about -7 dB relative to speech RMS."""
    n = int(RATE * duration)
    buf = [0.0] * n
    t = 0.2
    while t < duration - 0.1:
        start = int(t * RATE)
        for rep, gain in ((0.0, 1.0), (0.045, 0.45)):
            s0 = start + int(rep * RATE)
            for i in range(int(0.012 * RATE)):
                if s0 + i >= n:
                    break
                env = math.exp(-i / (0.0013 * RATE))
                noise = random.uniform(-1, 1)
                tone = (math.sin(2 * math.pi * 2600 * i / RATE) * 0.7
                        + math.sin(2 * math.pi * 5200 * i / RATE) * 0.5)
                buf[s0 + i] += amp * gain * env * (0.55 * noise + 0.45 * tone)
        t += 1.0 / clicks_per_sec + random.uniform(-0.03, 0.03)
    return buf


def mouse(duration, amp=0.45):
    """Trackpad/mouse button clicks: three short 1.8 kHz-damped ticks."""
    n = int(RATE * duration)
    buf = [0.0] * n
    for t in (0.8, 2.1, 3.4):
        s0 = int(t * RATE)
        for i in range(int(0.02 * RATE)):
            if s0 + i >= n:
                break
            env = math.exp(-i / (0.0008 * RATE))
            noise = random.uniform(-1, 1)
            buf[s0 + i] += amp * env * (0.6 * math.sin(2 * math.pi * 1800 * i / RATE) + 0.4 * noise)
    return buf


speech = read("speech.wav")
dur = len(speech) / RATE
kb = keyboard(dur)
write("clicks.wav", kb)
write("speech_with_typing.wav", [a + b for a, b in zip(speech, kb)])
write("speech_with_mouse.wav", [a + b for a, b in zip(speech, mouse(dur))])
fan = read("fan.wav")
write("speech_with_fan.wav", [s + 0.9 * fan[i % len(fan)] for i, s in enumerate(speech)])
print("synthetic fixtures written to", out)
