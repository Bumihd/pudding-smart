"""Einmaliges Setup: lädt die Modelle nach vision/models/. Der einzige Schritt mit Internet.

    ./start.sh --setup        (oder: uv run dog-setup)

Danach läuft alles offline: Beim normalen Start wird nichts mehr heruntergeladen.
"""

from __future__ import annotations

import logging
import os
import sys
import urllib.request

from . import config
from .offline import MODELS_DIR

log = logging.getLogger("setup")

GESTURE_URL = ("https://storage.googleapis.com/mediapipe-models/gesture_recognizer/"
               "gesture_recognizer/float16/latest/gesture_recognizer.task")


def whisper_name(cfg: dict) -> str | None:
    voice = cfg.get("voice", {})
    return str(voice.get("model", "small")) if voice.get("enabled", True) else None


def missing_models(cfg: dict) -> list[str]:
    """Was beim Start fehlt (ohne Netz geprüft)."""
    from .detectors import GESTURE_MODEL, YOLO_WEIGHTS

    missing = [p.name for p in (GESTURE_MODEL, YOLO_WEIGHTS) if not p.exists()]
    name = whisper_name(cfg)
    if name:
        from .voice import whisper_present

        if not whisper_present(name):
            missing.append(f"whisper-{name}")
    return missing


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s [setup] %(message)s", datefmt="%H:%M:%S")
    # Nur hier Downloads erlauben; Telemetrie bleibt trotzdem aus
    for key in ("YOLO_OFFLINE", "HF_HUB_OFFLINE", "TRANSFORMERS_OFFLINE"):
        os.environ.pop(key, None)
    MODELS_DIR.mkdir(exist_ok=True)
    cfg = config.load()

    from .detectors import GESTURE_MODEL, YOLO_WEIGHTS

    if not GESTURE_MODEL.exists():
        log.info("Lade MediaPipe-Gestenmodell ...")
        tmp = GESTURE_MODEL.with_suffix(".part")
        urllib.request.urlretrieve(GESTURE_URL, tmp)
        tmp.rename(GESTURE_MODEL)

    if not YOLO_WEIGHTS.exists():
        log.info("Lade YOLO26n-Gewichte ...")
        from .offline import disable_ultralytics_telemetry

        disable_ultralytics_telemetry()
        from ultralytics.utils.downloads import attempt_download_asset

        attempt_download_asset(str(YOLO_WEIGHTS))

    name = whisper_name(cfg)
    if name:
        from faster_whisper.utils import download_model

        from .voice import MODELS_DIR as WHISPER_DIR

        log.info("Prüfe Whisper-Modell '%s' (ca. 480 MB bei small) ...", name)
        download_model(name, cache_dir=str(WHISPER_DIR))

    left = missing_models(cfg)
    if left:
        log.error("Fehlt immer noch: %s", ", ".join(left))
        sys.exit(1)
    log.info("Alle Modelle lokal vorhanden in %s. Ab jetzt läuft alles offline.", MODELS_DIR)


if __name__ == "__main__":
    main()
