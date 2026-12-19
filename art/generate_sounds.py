# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy"]
# ///
"""Synthetisiert Puddings zwei Geräusche als kleine WAV-Dateien nach pet/sounds/.

Alles per Code erzeugt (kein fremdes Audiomaterial), daher frei verwendbar (CC0).
Bewusst leise und weich: kurze Hüllkurven, kein Klicken, Spitzenpegel ca. -6 dBFS.
In der App regelt config.json → sound.volume (Standard 20 %) die Lautstärke.

    uv run art/generate_sounds.py
"""

from __future__ import annotations

import wave
from pathlib import Path

import numpy as np

RATE = 22050
OUT = Path(__file__).resolve().parents[1] / "pet" / "sounds"
rng = np.random.default_rng(7)


def t(sec: float) -> np.ndarray:
    return np.arange(int(sec * RATE)) / RATE


def env(n: int, attack: float, release: float) -> np.ndarray:
    """Weiche Hüllkurve (Sinus-Rampen), verhindert Knacken."""
    e = np.ones(n)
    a, r = max(1, int(attack * RATE)), max(1, int(release * RATE))
    e[:a] = np.sin(np.linspace(0, np.pi / 2, a)) ** 2
    e[-r:] *= np.cos(np.linspace(0, np.pi / 2, r)) ** 2
    return e


def lowpass(x: np.ndarray, cutoff: float) -> np.ndarray:
    a = np.exp(-2 * np.pi * cutoff / RATE)
    y = np.empty_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = (1 - a) * v + a * acc
        y[i] = acc
    return y


def bandpass(x: np.ndarray, lo: float, hi: float) -> np.ndarray:
    return lowpass(x, hi) - lowpass(x, lo)


def tone(freqs: np.ndarray, harmonics=(1.0, 0.5, 0.25, 0.12)) -> np.ndarray:
    """Ton mit gleitender Frequenz (Array pro Sample) und ein paar Obertönen."""
    phase = 2 * np.pi * np.cumsum(freqs) / RATE
    return sum(a * np.sin(phase * (k + 1)) for k, a in enumerate(harmonics))


def silence(sec: float) -> np.ndarray:
    return np.zeros(int(sec * RATE))


def woof() -> np.ndarray:
    """Ein einzelnes, gedämpftes 'Wuff': tief, weich einsetzend, viel Hauch, kein scharfes Bellen."""
    n = len(t(0.22))
    f = np.interp(np.arange(n), [0, n * 0.35, n], [230, 265, 180])
    body = tone(f, (1.0, 0.45, 0.15))
    breath = bandpass(rng.standard_normal(n), 250, 1200) * 0.9
    return lowpass((body * 0.8 + breath) * env(n, 0.035, 0.14), 1400)


def yip() -> np.ndarray:
    n = len(t(0.12))
    f = np.interp(np.arange(n), [0, n * 0.3, n], [700, 950, 640])
    return lowpass(tone(f, (1.0, 0.4, 0.15)) * env(n, 0.008, 0.07), 4000)


SOUNDS = {
    # Bewusst nur zwei Momente: "Komm her" und Klick auf den Hund. Sonst bleibt er still.
    "woof_woof": woof,       # Name bleibt, ist aber nur noch ein leises "Wuff"
    "yip": yip,
}


def save(name: str, x: np.ndarray) -> None:
    x = x / (np.max(np.abs(x)) + 1e-9) * 0.5          # ca. -6 dBFS Spitze
    data = (x * 32767).astype("<i2").tobytes()
    with wave.open(str(OUT / f"{name}.wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data)


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    for name, fn in SOUNDS.items():
        save(name, fn())
    (OUT / "LICENSE.txt").write_text(
        "Alle Sounds in diesem Ordner wurden mit art/generate_sounds.py synthetisiert.\n"
        "Kein fremdes Audiomaterial. Lizenz: CC0 1.0 (gemeinfrei).\n", encoding="utf-8")
    print(f"{len(SOUNDS)} Sounds in {OUT}")


if __name__ == "__main__":
    main()
