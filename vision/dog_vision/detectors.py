"""MediaPipe-Gesten und YOLO26n-Objekte. Arbeitet nur auf Frames im Speicher."""

from __future__ import annotations

import logging
import os

# MediaPipe/LiteRT-Lograuschen unterdruecken
os.environ.setdefault("GLOG_minloglevel", "2")
os.environ.setdefault("TF_CPP_MIN_LOG_LEVEL", "2")
from pathlib import Path

import numpy as np

log = logging.getLogger(__name__)

GESTURES = {"Thumb_Up", "Thumb_Down", "Open_Palm", "Closed_Fist", "Victory", "ILoveYou", "Pointing_Up"}
OBJECTS = {"cup", "cell phone", "banana", "scissors", "cat", "pizza", "person"}

from .offline import MODELS_DIR, disable_ultralytics_telemetry, require

# Modelle kommen nur aus vision/models/ (Download nur per ./start.sh --setup, siehe setup_models.py)
GESTURE_MODEL = MODELS_DIR / "gesture_recognizer.task"
YOLO_WEIGHTS = MODELS_DIR / "yolo26n.pt"


def _is_pointing(lm) -> bool:
    """Zeigefinger ausgestreckt, Mittel- und Ringfinger eingeklappt (Abstände zum Handgelenk)."""
    def d(a: int, b: int) -> float:
        return ((lm[a].x - lm[b].x) ** 2 + (lm[a].y - lm[b].y) ** 2) ** 0.5
    index_out = d(8, 0) > 1.15 * d(6, 0) and d(8, 5) > 0.6 * d(5, 0)
    middle_in = d(12, 0) < 1.05 * d(10, 0)
    ring_in = d(16, 0) < 1.05 * d(14, 0)
    return index_out and middle_in and ring_in


class GestureDetector:
    def __init__(self, min_score: float = 0.6):
        import mediapipe as mp
        from mediapipe.tasks import python as mp_python
        from mediapipe.tasks.python import vision as mp_vision

        self._mp = mp
        self.min_score = min_score
        options = mp_vision.GestureRecognizerOptions(
            base_options=mp_python.BaseOptions(model_asset_path=str(require(GESTURE_MODEL, "Gestenmodell"))),
            running_mode=mp_vision.RunningMode.VIDEO,
            num_hands=2,
        )
        self._recognizer = mp_vision.GestureRecognizer.create_from_options(options)
        self._last_ts = -1
        self.hand_seen = False
        self.tip: tuple[float, float] | None = None     # Zeigefingerspitze (normiert)
        self.hand_size: float | None = None
        self.pointing = False        # Zeigefinger gestreckt, Mittel- und Ringfinger eingeklappt
        self.raw: list[tuple[str, float]] = []    # beste Geste pro Hand, auch unter der Schwelle

    def detect(self, rgb: np.ndarray, ts_ms: int) -> dict[str, float]:
        ts_ms = max(ts_ms, self._last_ts + 1)  # VIDEO-Modus verlangt streng steigende Zeitstempel
        self._last_ts = ts_ms
        image = self._mp.Image(image_format=self._mp.ImageFormat.SRGB, data=rgb)
        result = self._recognizer.recognize_for_video(image, ts_ms)
        self.hand_seen = bool(result.hand_landmarks)
        self.tip = self.hand_size = None
        self.pointing = False
        if result.hand_landmarks:
            lm = result.hand_landmarks[0]
            self.tip = (lm[8].x, lm[8].y)
            self.hand_size = ((lm[0].x - lm[9].x) ** 2 + (lm[0].y - lm[9].y) ** 2) ** 0.5
            self.pointing = _is_pointing(lm)
        found: dict[str, float] = {}
        self.raw = [(h[0].category_name, round(h[0].score, 2)) for h in result.gestures if h]
        for hand in result.gestures:
            if not hand:
                continue
            top = hand[0]
            if top.category_name in GESTURES and top.score >= self.min_score:
                found[top.category_name] = max(found.get(top.category_name, 0.0), top.score)
        return found

    def close(self) -> None:
        self._recognizer.close()


class ObjectDetector:
    def __init__(self, min_conf: float = 0.35, per_class: dict[str, float] | None = None,
                 min_area: float = 0.012):
        import torch

        disable_ultralytics_telemetry()
        from ultralytics import YOLO

        # Datei muss existieren, sonst würde Ultralytics sie aus dem Netz holen
        self._model = YOLO(str(require(YOLO_WEIGHTS, "YOLO-Gewichte")))
        self.device = "mps" if torch.backends.mps.is_available() else "cpu"
        self.min_conf = min_conf
        self.per_class = per_class or {}     # z.B. person strenger, sonst meldet er dich ständig
        self.min_area = min_area             # Anteil am Bild: winzige Treffer im Hintergrund ignorieren
        self.candidates: list[dict] = []     # alles ab 20 %, mit Grund (Diagnose)
        names = self._model.names
        self._class_ids = [i for i, n in names.items() if n in OBJECTS]
        log.info("YOLO auf %s, Klassen: %s", self.device, [names[i] for i in self._class_ids])

    def detect(self, bgr: np.ndarray) -> dict[str, float]:
        results = self._model.predict(
            bgr,
            classes=self._class_ids,
            conf=min(0.2, self.min_conf),     # knappe Fehlschläge für die Diagnose mitnehmen
            device=self.device,
            imgsz=640,
            verbose=False,
        )
        found: dict[str, float] = {}
        self.candidates = []
        for r in results:
            for cls, conf, area in zip(r.boxes.cls.tolist(), r.boxes.conf.tolist(),
                                       (r.boxes.xywhn[:, 2] * r.boxes.xywhn[:, 3]).tolist()):
                name = r.names[int(cls)]
                need = self.per_class.get(name, self.min_conf)
                why = ""
                if conf < need:
                    why = "unsicher (< %d %%)" % round(need * 100)
                elif name != "person" and area < self.min_area:
                    why = "zu klein (< %.1f %%)" % (self.min_area * 100)
                self.candidates.append({"label": name, "conf": round(float(conf), 2),
                                        "area": round(float(area) * 100, 1), "ok": not why, "why": why})
                if why:
                    continue
                found[name] = max(found.get(name, 0.0), float(conf))
        return found
