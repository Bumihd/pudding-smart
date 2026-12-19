"""Webcam + Mikrofon -> Gesten/Objekte/Sprachkommandos -> JSON-Events per WebSocket (ws://localhost:8765).

Event-Format:
  {"type": "gesture"|"object", "label": "Thumb_Up", "confidence": 0.91, "ts": 1734380000.12}
  {"type": "voice", "label": "komm her", "text": "Pudding, komm her.", "ts": ...}

Es werden keine Bilder und keine Tonaufnahmen gespeichert: Frames und Audio leben nur im RAM
und werden nach der Auswertung verworfen.

Kamera und Mikrofon lassen sich per Hotkey (dog-desktop, config.json → sensors) abschalten.
Dann wird die Kamera freigegeben und der Mikrofon-Stream geschlossen.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import signal
import sys
import threading
import time

import cv2
import websockets

from . import config
from .offline import HOST
from .debounce import Debouncer
from .circle import CircleDetector
from .detectors import GESTURES, OBJECTS, GestureDetector, ObjectDetector

log = logging.getLogger("dog_vision")
DESKTOP_URL = "ws://127.0.0.1:8766"


class Sensors:
    """An/Aus für Kamera und Mikrofon, umgeschaltet vom Hotkey im Desktop-Helper."""

    def __init__(self, enabled: bool) -> None:
        self.active = threading.Event()
        if enabled:
            self.active.set()
        self.voice = None

    def set(self, enabled: bool) -> None:
        if enabled == self.active.is_set():
            return
        log.info("Kamera und Mikrofon %s", "AN" if enabled else "AUS")
        if enabled:
            self.active.set()
            if self.voice:
                self.voice.resume()
        else:
            self.active.clear()
            if self.voice:
                self.voice.pause()


async def follow_desktop(sensors: Sensors, hub: "EventHub") -> None:
    """Hört beim Desktop-Helper mit, ob Kamera und Mikrofon an sein sollen und ob die Diagnose läuft."""
    while True:
        try:
            async with websockets.connect(DESKTOP_URL) as ws:
                async for raw in ws:
                    msg = json.loads(raw)
                    if msg.get("type") == "sensors":
                        sensors.set(bool(msg.get("enabled", True)))
                    elif msg.get("type") == "diag":
                        if hub.diag != bool(msg.get("enabled", False)):
                            hub.diag = bool(msg.get("enabled", False))
                            log.info("Diagnose %s", "AN" if hub.diag else "AUS")
        except (OSError, websockets.WebSocketException, json.JSONDecodeError):
            pass
        await asyncio.sleep(3)


class EventHub:
    """Verteilt Events an alle verbundenen WebSocket-Clients."""

    def __init__(self) -> None:
        self.clients: set = set()
        self.diag = False            # Diagnose an (Hotkey im Desktop-Helper): Rohdaten mitsenden

    async def handler(self, ws) -> None:
        self.clients.add(ws)
        log.info("Client verbunden (%d)", len(self.clients))
        try:
            await ws.send(json.dumps({"type": "hello", "label": "vision", "ts": time.time()}))
            async for _ in ws:  # eingehende Nachrichten ignorieren
                pass
        except websockets.ConnectionClosed:
            pass  # Client hat ohne Close-Frame beendet (z.B. Godot geschlossen)
        finally:
            self.clients.discard(ws)
            log.info("Client getrennt (%d)", len(self.clients))

    def broadcast(self, event: dict, quiet: bool = False) -> None:
        msg = json.dumps(event)
        if not quiet:
            log.info("Event: %s", msg)
        websockets.broadcast(self.clients, msg)

    def diag_event(self, event: dict) -> None:
        """Diagnose-Daten nur senden, wenn die Diagnose an ist, und nicht ins Terminal schreiben."""
        if self.diag:
            self.broadcast(event, quiet=True)


def open_camera(index: int) -> cv2.VideoCapture | None:
    """Muss im Haupt-Thread laufen: nur dort kann macOS die Kamera-Freigabe abfragen."""
    cap = cv2.VideoCapture(index, cv2.CAP_AVFOUNDATION)
    if cap.isOpened():
        return cap
    host = os.environ.get("TERM_PROGRAM", "deine Terminal-App")
    log.error(
        "Kamera %s laesst sich nicht oeffnen.\n"
        "  - Erscheint ein macOS-Dialog 'moechte auf die Kamera zugreifen': Erlauben und neu starten.\n"
        "  - Sonst: Systemeinstellungen > Datenschutz & Sicherheit > Kamera > die App einschalten,\n"
        "    in der dieses Terminal laeuft (hier: %s). Danach die App neu starten.\n"
        "  - Taucht die App dort nicht auf: ./start.sh einmal aus der macOS-App 'Terminal' starten.\n"
        "  - Andere Kamera? ./start.sh --camera 1",
        index,
        host,
    )
    return None


async def _reopen_camera(index: int):
    """Läuft im Haupt-Thread (Event-Loop), weil macOS die Kamera dort öffnen will."""
    return open_camera(index)


def camera_loop(cap, hub: EventHub, loop: asyncio.AbstractEventLoop, stop: threading.Event, args,
                sensors: Sensors) -> None:
    def configure(c) -> None:
        c.set(cv2.CAP_PROP_FRAME_WIDTH, 640)
        c.set(cv2.CAP_PROP_FRAME_HEIGHT, 480)

    configure(cap)

    gestures = GestureDetector(min_score=args.gesture_score)
    ocfg = config.load().get("objects", {})
    per_class = {k: float(v) for k, v in ocfg.get("min_conf_per_class", {}).items()}
    objects = ObjectDetector(min_conf=float(ocfg.get("min_conf", args.object_conf)), per_class=per_class,
                             min_area=float(ocfg.get("min_area", 0.012)))
    log.info("Objekte ab %.0f %% Sicherheit %s, mindestens %.1f %% des Bildes", objects.min_conf * 100,
             {k: f"{v:.0%}" for k, v in per_class.items()}, objects.min_area * 100)
    overrides = config.debounce_overrides(config.load())
    obj_stable = float(ocfg.get("stable_s", args.stable))
    obj_cooldown = float(ocfg.get("cooldown_s", args.cooldown))
    for name in OBJECTS:
        overrides.setdefault(name, (obj_stable, obj_cooldown))
    debouncer = Debouncer(stable_s=args.stable, cooldown_s=args.cooldown,
                          gap_s=float(ocfg.get("gap_s", 1.0)), overrides=overrides)
    for label, (st, cd) in sorted(overrides.items()):
        if label in OBJECTS:
            continue
        log.info("Shortcut-Geste %s: %.1f s halten, %.0f s Cooldown", label, st, cd)
    period = 1.0 / args.fps
    hand_period = 1.0 / max(args.fps, args.hand_fps)   # mit Hand im Bild schneller (Kreisgeste)
    circle = CircleDetector()
    circle_cooldown = float(config.load().get("gestures", {}).get("Circle", {}).get("cooldown_s", 45.0))
    last_circle = -1.0e9
    last_pointing = -1.0e9
    last_diag = -1.0e9
    frames: list[float] = []
    last_objects: dict[str, float] = {}
    last_yolo = -1.0e9
    t0 = time.monotonic()
    log.info("Erkennung laeuft mit %.1f FPS (%.0f FPS mit Hand im Bild)", args.fps, 1.0 / hand_period)

    try:
        while not stop.is_set():
            if not sensors.active.is_set():
                if cap is not None:
                    cap.release()       # Kamera wirklich frei, Lämpchen aus
                    cap = None
                    log.info("Kamera aus")
                loop.call_soon_threadsafe(hub.diag_event, {"type": "diag_frame", "camera": False, "ts": time.time()})
                sensors.active.wait(0.5)
                continue
            if cap is None:
                cap = asyncio.run_coroutine_threadsafe(_reopen_camera(args.camera), loop).result(15)
                if cap is None:
                    time.sleep(3)
                    continue
                configure(cap)
                log.info("Kamera an")
            started = time.monotonic()
            ok, frame = cap.read()
            if not ok:
                time.sleep(0.2)
                continue

            rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
            scores: dict[str, float] = {}
            scores.update(gestures.detect(rgb, int((started - t0) * 1000)))
            if started - last_yolo >= period * 0.95:   # Objekte weiter nur mit Grundtakt
                last_objects = objects.detect(frame)
                last_yolo = started
            scores.update(last_objects)
            del frame, rgb  # nichts wird aufbewahrt

            # Kreis mit dem Zeigefinger = Trick; bewegter Finger ist kein ruhiges Pointing_Up
            # Kreis zählt nur mit Zeigefinger-Pose (kurze Aussetzer bei schneller Bewegung erlaubt)
            if gestures.pointing:
                last_pointing = started
            tip = gestures.tip if started - last_pointing <= 0.35 else None
            if circle.update(tip, gestures.hand_size, started) and started - last_circle >= circle_cooldown:
                last_circle = started
                loop.call_soon_threadsafe(hub.broadcast, {
                    "type": "gesture", "label": "Circle", "confidence": 1.0, "ts": time.time()})
            if circle.moving:
                scores.pop("Pointing_Up", None)

            if args.debug and scores:
                log.debug("Roh: %s", scores)

            fired = debouncer.update(set(scores), started)
            frames = [f for f in frames if started - f < 2.0] + [started]
            if hub.diag and started - last_diag >= 0.25:
                last_diag = started
                loop.call_soon_threadsafe(hub.diag_event, {
                    "type": "diag_frame",
                    "fps": round(len(frames) / 2.0, 1),
                    "hand": gestures.hand_seen,
                    "pointing": gestures.pointing,
                    "gestures": gestures.raw,
                    "circle": round(circle.progress, 2),
                    "circle_why": circle.why,
                    "objects": objects.candidates,
                    "tracks": debouncer.status(started),
                    "ts": time.time(),
                })
            for label in fired:
                event = {
                    "type": "gesture" if label in GESTURES else "object",
                    "label": label,
                    "confidence": round(scores[label], 3),
                    "ts": time.time(),
                }
                loop.call_soon_threadsafe(hub.broadcast, event)

            wait = hand_period if gestures.hand_seen else period
            time.sleep(max(0.0, wait - (time.monotonic() - started)))
    except Exception:
        log.exception("Kamera-Schleife abgestuerzt")
        loop.call_soon_threadsafe(loop.stop)
    finally:
        if cap is not None:
            cap.release()
        gestures.close()


async def serve(args, cap) -> None:
    hub = EventHub()
    cfg = config.load()
    sensors = Sensors(bool(cfg.get("sensors", {}).get("enabled", True)))
    loop = asyncio.get_running_loop()
    stop = threading.Event()
    done = asyncio.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, done.set)

    async with websockets.serve(hub.handler, HOST, args.port):
        log.info("WebSocket auf ws://%s:%d", HOST, args.port)
        if cap is None:
            log.info("--no-camera: nur Server (zum Testen mit tools/send_event.py)")
        else:
            threading.Thread(target=camera_loop, args=(cap, hub, loop, stop, args, sensors), daemon=True).start()
        voice_cfg = cfg.get("voice", {})
        if voice_cfg.get("enabled", True) and not args.no_voice:
            from .voice import VoiceProcess

            def on_voice(ev: dict) -> None:
                send = hub.diag_event if ev.get("type") == "voice_diag" else hub.broadcast
                loop.call_soon_threadsafe(send, ev)

            sensors.voice = VoiceProcess(voice_cfg, on_voice)
            if not sensors.active.is_set():
                sensors.voice.pause()
            sensors.voice.start()
        follower = asyncio.create_task(follow_desktop(sensors, hub))
        await done.wait()
        follower.cancel()
    stop.set()
    if sensors.voice:
        sensors.voice.stop()


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--port", type=int, default=8765)
    p.add_argument("--camera", type=int, default=0)
    p.add_argument("--fps", type=float, default=4.0)
    p.add_argument("--hand-fps", type=float, default=12.0, help="Takt, solange eine Hand im Bild ist")
    p.add_argument("--stable", type=float, default=1.0, help="Sekunden stabil bis Event")
    p.add_argument("--cooldown", type=float, default=60.0, help="Sekunden Cooldown pro Label")
    p.add_argument("--gesture-score", type=float, default=0.6)
    p.add_argument("--object-conf", type=float, default=0.45)
    p.add_argument("--no-camera", action="store_true")
    p.add_argument("--no-voice", action="store_true", help="ohne Mikrofon/Wort-Erkennung")
    p.add_argument("--debug", action="store_true")
    args = p.parse_args()

    logging.basicConfig(
        level=logging.DEBUG if args.debug else logging.INFO,
        format="%(asctime)s [vision] %(message)s",
        datefmt="%H:%M:%S",
    )
    from .setup_models import missing_models

    cfg = config.load()
    if args.no_voice:
        cfg.setdefault("voice", {})["enabled"] = False
    missing = missing_models(cfg)
    if missing and not args.no_camera:
        log.error("Modelle fehlen: %s. Zur Laufzeit wird nichts heruntergeladen.\n"
                  "Einmalig holen mit:  ./start.sh --setup", ", ".join(missing))
        sys.exit(1)
    cap = None
    if not args.no_camera:
        cap = open_camera(args.camera)
        if cap is None:
            sys.exit(1)
    try:
        asyncio.run(serve(args, cap))
    except RuntimeError as e:  # loop.stop() bei Kamera-Fehler
        log.error("Beendet: %s", e)
    finally:
        if cap is not None:
            cap.release()
        logging.shutdown()
        os._exit(0)   # keine hängenden Hintergrund-Threads (Kamera, Sprache) beim Beenden


if __name__ == "__main__":
    main()
