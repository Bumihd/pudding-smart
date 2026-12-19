"""Offline-Betrieb: zur Laufzeit gehen keine Daten nach außen.

Wird beim Import von dog_vision zuerst ausgeführt, also bevor ultralytics, huggingface_hub
oder mediapipe geladen werden. Modelle kommen nur aus vision/models/ (einmalig per
`./start.sh --setup` geholt), Server binden nur an 127.0.0.1.
"""

from __future__ import annotations

import os
from pathlib import Path

HOST = "127.0.0.1"                      # alle Server nur lokal
MODELS_DIR = Path(__file__).resolve().parents[1] / "models"
SETUP_HINT = "Modelle einmalig holen mit:  ./start.sh --setup"

_ENV = {
    "YOLO_OFFLINE": "1",                # Ultralytics: keine Online-Prüfung (DNS), keine Downloads
    "HF_HUB_OFFLINE": "1",              # Hugging Face (Whisper): nur lokaler Cache
    "HF_HUB_DISABLE_TELEMETRY": "1",
    "TRANSFORMERS_OFFLINE": "1",
    "DO_NOT_TRACK": "1",
}


def lock_down() -> None:
    """Umgebungsvariablen fest setzen (nicht nur als Vorgabe)."""
    os.environ.update(_ENV)


def disable_ultralytics_telemetry() -> None:
    """Ultralytics schickt sonst Nutzungsdaten an Google Analytics (settings 'sync')."""
    from ultralytics import settings

    if settings.get("sync", True):
        settings.update({"sync": False})
    from ultralytics.utils import events

    events.events.enabled = False      # auch im laufenden Prozess sicher aus


def require(path: Path, what: str) -> Path:
    if not path.exists():
        raise FileNotFoundError(f"{what} fehlt: {path}\n{SETUP_HINT}")
    return path
