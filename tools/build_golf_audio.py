"""Synthesize the six golf WAVs without recorded or external inputs."""
from __future__ import annotations

import argparse
import math
import random
import struct
import wave
from pathlib import Path

RATE = 44_100
OVERLAP = RATE // 8
ROOT = Path(__file__).resolve().parents[1]
SHOTS = {
    "golf_hit": (0.30, 370, 120, 42, 0.43, 0.64, 2600, 420),
    "golf_putt": (0.13, 1040, 450, 57, 0.22, 0.35, 4500, 3800),
    "golf_cup": (0.49, 390, 213, 17, 0.53, 0.35, 1500, 220),
    "golf_splash": (0.64, 115, 58, 11, 0.09, 0.83, 1580, 240),
}
AMBIENCE = {"links_amb": (8, 153, 0.24), "park_amb": (9, 272, 0.14)}


def low_pass(value: float, source: float, hz: float) -> float:
    return value + (source - value) * (1.0 - math.exp(-math.tau * hz / RATE))


def strike(name: str) -> list[float]:
    seconds, high_tone, low_tone, decay, tone_mix, noise_mix, high_filter, low_filter = SHOTS[name]
    rng = random.Random(name)
    samples = []
    color = 0.0
    rumble = 0.0
    phase = 0.0
    for i in range(round(RATE * seconds)):
        t = i / RATE
        frequency = low_tone + (high_tone - low_tone) * math.exp(-t * 52)
        phase += math.tau * frequency / RATE
        color = low_pass(color, rng.uniform(-1.0, 1.0), high_filter)
        rumble = low_pass(rumble, color, low_filter)
        tone = math.sin(phase) + 0.26 * math.sin(phase * 1.67)
        noise = color - rumble
        envelope = min(1.0, t * 850) * math.exp(-t * decay)
        end = min(1.0, max(0.0, (seconds - t) * 90.0))
        samples.append((tone * tone_mix + noise * noise_mix) * envelope * end)
    return samples


def ambience(name: str) -> list[float]:
    seconds, seed, level = AMBIENCE[name]
    rng = random.Random(seed)
    samples = []
    murmur = 0.0
    breeze = 0.0
    count = seconds * RATE
    for i in range(count + OVERLAP):
        t = i / RATE
        noise = rng.uniform(-1.0, 1.0)
        murmur = low_pass(murmur, noise, 220)
        breeze = low_pass(breeze, noise, 930)
        gust = 0.72 + 0.15 * math.sin(t * 1.7) + 0.11 * math.sin(t * 2.87)
        value = (1.6 * murmur + 0.75 * breeze) * gust * level
        if name == "park_amb":
            for start, frequency in ((1.6, 2240), (4.4, 1800), (6.0, 2450)):
                age = t - start
                if 0.0 < age < 0.16:
                    chirp = math.sin(math.tau * (frequency * age + 4400.0 * age * age))
                    value += 0.035 * chirp * math.sin(math.pi * age / 0.16) ** 2
        samples.append(value)
    tail = []
    for i in range(OVERLAP):
        blend = (1.0 - math.cos(math.pi * i / (OVERLAP - 1))) * 0.5
        tail.append(samples[count + i] * (1.0 - blend) + samples[i] * blend)
    return samples[OVERLAP:count] + tail


def write_pcm(path: Path, samples: list[float]) -> None:
    frames = [round(32767 * max(-1.0, min(1.0, value))) for value in samples]
    with wave.open(str(path), "wb") as stream:
        stream.setparams((1, 2, RATE, len(frames), "NONE", "not compressed"))
        stream.writeframes(struct.pack(f"<{len(frames)}h", *frames))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "game/assets/sfx")
    options = parser.parse_args()
    options.output.mkdir(parents=True, exist_ok=True)
    for name in (*SHOTS, *AMBIENCE):
        samples = strike(name) if name in SHOTS else ambience(name)
        write_pcm(options.output / f"{name}.wav", samples)


if __name__ == "__main__":
    main()
