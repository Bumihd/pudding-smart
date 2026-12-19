"""Wort-Erkennung: Mikrofon -> Sprachabschnitte -> faster-whisper (lokal) -> Kommando.

Läuft komplett auf dem Mac, nichts geht ins Internet (das Whisper-Modell wird einmalig nach
vision/models/whisper geladen). Audio lebt nur im RAM und wird nach der Auswertung verworfen.

Ein Kommando braucht das Weckwort ("Pudding, komm her"). Erkannt wird unscharf, damit
"Puding" oder "Budding" auch zählen. Kommandos stehen in config.json unter voice.commands.

Event: {"type": "voice", "label": "komm her", "text": "Pudding, komm her.", "ts": ...}
       label "" = nur der Name wurde gerufen.
"""

from __future__ import annotations

import difflib
import logging
import queue
import re
import threading
import time
from pathlib import Path
from typing import Callable

import numpy as np

log = logging.getLogger("voice")

RATE = 16000
BLOCK = 480                 # 30 ms
PRE_ROLL = 10               # Blöcke vor dem Sprachbeginn mitnehmen
END_SILENCE = 0.7           # s Stille beendet einen Abschnitt
MIN_SPEECH = 0.35
MAX_SPEECH = 6.0
MODELS_DIR = Path(__file__).resolve().parents[1] / "models" / "whisper"


def whisper_present(name: str) -> bool:
    """Ohne faster-whisper zu importieren (der Import würde im Kamera-Prozess OpenCV stören)."""
    return any(MODELS_DIR.glob(f"models--*faster-whisper-{name}/snapshots/*/model.bin"))


def local_whisper_path(name: str) -> str:
    """Pfad des lokal vorhandenen Modells, ohne Netz (Download nur per ./start.sh --setup)."""
    from faster_whisper.utils import download_model

    from .offline import SETUP_HINT

    try:
        return download_model(name, local_files_only=True, cache_dir=str(MODELS_DIR))
    except Exception as exc:
        raise FileNotFoundError(f"Whisper-Modell '{name}' fehlt in {MODELS_DIR}\n{SETUP_HINT}") from exc


def normalize(text: str) -> list[str]:
    text = text.lower().replace("ß", "ss")
    return [w for w in re.split(r"[^a-zäöü0-9]+", text) if w]


def _similar(a: str, b: str) -> float:
    return difflib.SequenceMatcher(None, a, b).ratio()


def _word_match(expected: str, heard: str) -> bool:
    """Kurze Wörter müssen exakt passen ("ein" ist nicht "nein"), längere dürfen leicht abweichen."""
    if len(expected) <= 4:
        return heard == expected
    return _similar(expected, heard) >= 0.8


def match_command(text: str, wake_word: str, phrases: list[str], require_wake: bool = True) -> str | None:
    """Liefert die passende Phrase, "" für nur das Weckwort, None für nichts."""
    words = normalize(text)
    wake = normalize(wake_word)[0] if wake_word else ""
    start = 0
    if wake:
        hits = [i for i, w in enumerate(words) if _similar(w, wake) >= 0.72]
        if not hits:
            if require_wake:
                return None
        else:
            start = hits[0] + 1
    rest = words[start:]
    best, best_len = None, 0
    for phrase in phrases:
        pw = normalize(phrase)
        if pw and all(any(_word_match(p, w) for w in rest) for p in pw) and len(pw) > best_len:
            best, best_len = phrase, len(pw)
    if best is not None:
        return best
    return "" if wake and start > 0 else None


class VoiceListener(threading.Thread):
    """Hört im Hintergrund zu. pause()/resume() schalten das Mikrofon wirklich ab und an."""

    def __init__(self, cfg: dict, on_command: Callable[[dict], None]) -> None:
        super().__init__(daemon=True, name="voice")
        self.wake_word = str(cfg.get("wake_word", "Pudding"))
        self.require_wake = bool(cfg.get("require_wake_word", True))
        self.phrases = [p for p in cfg.get("commands", {}) if not p.startswith("_")]
        self.model_name = str(cfg.get("model", "small"))
        self.on_command = on_command
        self._blocks: queue.Queue = queue.Queue()
        self._active = threading.Event()
        self._active.set()
        self._stop = threading.Event()
        self._stream = None
        self._lock = threading.Lock()

    # ---- Steuerung -----------------------------------------------------------------------
    def pause(self) -> None:
        self._active.clear()
        self._close_stream()
        log.info("Mikrofon aus")

    def resume(self) -> None:
        self._active.set()
        log.info("Mikrofon an")

    def stop(self) -> None:
        self._stop.set()
        self._active.set()
        self._close_stream()

    def _open_stream(self) -> None:
        import sounddevice as sd

        with self._lock:
            if self._stream is None:
                self._stream = sd.InputStream(samplerate=RATE, channels=1, dtype="float32",
                                              blocksize=BLOCK, callback=self._callback)
                self._stream.start()

    def _close_stream(self) -> None:
        with self._lock:
            if self._stream is not None:
                self._stream.stop()
                self._stream.close()
                self._stream = None
        while not self._blocks.empty():
            self._blocks.get_nowait()

    def _callback(self, indata, frames, t, status) -> None:
        self._blocks.put(indata[:, 0].copy())

    # ---- Ablauf --------------------------------------------------------------------------
    def run(self) -> None:
        try:
            from faster_whisper import WhisperModel

            log.info("Lade Whisper-Modell '%s' aus %s ...", self.model_name, MODELS_DIR)
            model = WhisperModel(local_whisper_path(self.model_name), device="cpu", compute_type="int8")
        except Exception:
            log.exception("Whisper nicht verfügbar, Wort-Erkennung aus")
            return
        prompt = f"{self.wake_word}, " + ". ".join(self.phrases) + "."
        log.info("Wort-Erkennung bereit. Weckwort '%s', Kommandos: %s", self.wake_word, ", ".join(self.phrases))

        while not self._stop.is_set():
            self._active.wait()
            if self._stop.is_set():
                break
            try:
                self._open_stream()
            except Exception as exc:
                log.error("Mikrofon lässt sich nicht öffnen (%s). Freigabe unter Systemeinstellungen > "
                          "Datenschutz & Sicherheit > Mikrofon für dein Terminal erlauben.", exc)
                self._active.clear()
                continue
            segment = self._next_segment()
            if segment is None:
                continue
            started = time.monotonic()
            segs, _ = model.transcribe(segment, language="de", beam_size=1, initial_prompt=prompt,
                                       condition_on_previous_text=False, vad_filter=False)
            text = " ".join(s.text for s in segs if s.no_speech_prob < 0.6).strip()
            del segment
            secs = round(time.monotonic() - started, 2)
            if not text:
                self._diag({"status": "nichts verstanden", "secs": secs})
                continue
            label = match_command(text, self.wake_word, self.phrases, self.require_wake)
            if label is None:          # fremde Gespräche nicht mitschreiben, auch nicht in der Diagnose
                self._diag({"status": "ohne Pudding verworfen", "words": len(text.split()), "secs": secs})
                continue
            self._diag({"status": "Befehl" if label else "nur Name", "label": label, "text": text, "secs": secs})
            log.info("Gehört (%.2f s): %r -> %s", time.monotonic() - started, text, label or "Name")
            self.on_command({"type": "voice", "label": label, "text": text, "ts": time.time()})
        self._close_stream()

    def _diag(self, data: dict) -> None:
        """Diagnose-Info (der Vision-Service reicht sie nur bei eingeschalteter Diagnose weiter)."""
        try:
            self.on_command({"type": "voice_diag", "ts": time.time(), **data})
        except Exception:
            pass

    def _next_segment(self) -> np.ndarray | None:
        """Wartet auf einen Sprachabschnitt (einfache Energie-Schwelle mit Grundrauschen)."""
        floor = 0.004
        pre: list[np.ndarray] = []
        speech: list[np.ndarray] = []
        quiet = 0.0
        voiced = 0.0                # nur laute Blöcke zählen (Vorlauf und Pausen nicht)
        while self._active.is_set() and not self._stop.is_set():
            try:
                block = self._blocks.get(timeout=0.5)
            except queue.Empty:
                continue
            rms = float(np.sqrt(np.mean(block * block)))
            threshold = max(floor * 3.0, 0.01)
            now = time.monotonic()
            if now - getattr(self, "_last_level", 0.0) >= 1.0:
                self._last_level = now
                self._diag({"status": "Pegel", "level": round(rms, 4), "threshold": round(threshold, 4),
                            "speaking": bool(speech)})
            if not speech:
                floor = 0.95 * floor + 0.05 * min(rms, 0.05)
                pre = (pre + [block])[-PRE_ROLL:]
                if rms > threshold:
                    speech = pre + [block]
                    quiet = 0.0
                    voiced = BLOCK / RATE
                continue
            speech.append(block)
            loud = rms >= threshold * 0.7
            quiet = 0.0 if loud else quiet + BLOCK / RATE
            voiced += BLOCK / RATE if loud else 0.0
            length = len(speech) * BLOCK / RATE
            if quiet >= END_SILENCE or length >= MAX_SPEECH:
                if voiced >= MIN_SPEECH:
                    return np.concatenate(speech)
                speech, pre = [], []
        return None


# ---- Eigener Prozess --------------------------------------------------------------------
# faster-whisper bringt PyAV mit, dessen libavdevice dieselben Objective-C-Klassen wie OpenCV
# enthält (AVFFrameReceiver ...). Im selben Prozess öffnet OpenCV die Kamera dann nicht mehr.
# Deshalb läuft die Wort-Erkennung in einem eigenen Python-Prozess.

def _child(cfg: dict, events, active, stopped) -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s [voice] %(message)s", datefmt="%H:%M:%S")
    from .offline import lock_down

    lock_down()
    logging.getLogger("faster_whisper").setLevel(logging.WARNING)
    import os

    parent = os.getppid()
    listener = VoiceListener(cfg, events.put)
    if not active.is_set():
        listener.pause()
    listener.start()
    on = active.is_set()
    while not stopped.is_set() and listener.is_alive() and os.getppid() == parent:
        now = active.wait(0.2)
        if now != on:
            listener.resume() if now else listener.pause()
            on = now
        if not now:
            time.sleep(0.2)
    listener.stop()
    events.cancel_join_thread()   # beim Beenden nicht auf die Queue warten
    os._exit(0)                   # Whisper-Threads nicht abwarten


class VoiceProcess:
    """Gleiche Steuerung wie VoiceListener (start/pause/resume/stop), aber als Unterprozess."""

    def __init__(self, cfg: dict, on_command: Callable[[dict], None]) -> None:
        import multiprocessing as mp

        ctx = mp.get_context("spawn")
        self._events = ctx.Queue()
        self._active = ctx.Event()
        self._active.set()
        self._stopped = ctx.Event()
        self._proc = ctx.Process(target=_child, args=(cfg, self._events, self._active, self._stopped),
                                 name="dog-voice", daemon=True)
        self._on_command = on_command
        self._reader = threading.Thread(target=self._read, daemon=True, name="voice-reader")

    def start(self) -> None:
        # Das Startskript (importiert OpenCV) nicht im Kindprozess erneut laden
        import sys

        main = sys.modules["__main__"]
        path = main.__dict__.pop("__file__", None)
        try:
            self._proc.start()
        finally:
            if path is not None:
                main.__file__ = path
        self._reader.start()

    def _read(self) -> None:
        while not self._stopped.is_set():
            try:
                ev = self._events.get(timeout=0.5)
            except queue.Empty:
                if not self._proc.is_alive():
                    if self._stopped.is_set():
                        return
                    log.warning("Wort-Erkennung beendet (Exit-Code %s)", self._proc.exitcode)
                    return
                continue
            self._on_command(ev)

    def pause(self) -> None:
        self._active.clear()

    def resume(self) -> None:
        self._active.set()

    def stop(self) -> None:
        self._stopped.set()
        self._active.set()
        self._proc.join(timeout=3)
        if self._proc.is_alive():
            self._proc.terminate()
