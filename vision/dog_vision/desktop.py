"""Desktop-Helper: Fensterpositionen und Hotkey für den Hund, per WebSocket.

    uv run dog-desktop            # ws://127.0.0.1:8766, alle 500 ms
    uv run dog-desktop --print    # einmal ausgeben und beenden (Debug)

Hotkeys (RegisterEventHotKey, brauchen keine Bedienungshilfen-Berechtigung):
    shortcuts.hotkey (ctrl+alt+cmd+g)  App-Gesten an/aus
        {"type": "shortcuts", "enabled": true, "hotkey": "ctrl+alt+cmd+g", "changed": false}
    sensors.hotkey   (ctrl+alt+cmd+m)  Kamera und Mikrofon an/aus (der Vision-Service hört mit)
    diagnose.hotkey  (ctrl+alt+cmd+d)  Diagnose-Fenster an/aus (Vision sendet dann Rohdaten mit)
        {"type": "sensors", "enabled": true, "hotkey": "ctrl+alt+cmd+m", "changed": false}

Nutzt CGWindowListCopyWindowInfo. Position und Größe der Fenster gibt macOS ohne
Bildschirmaufnahme-Berechtigung heraus; Fenstertitel oder Inhalte werden nicht gelesen.

Nachricht (alle Werte in Punkten, Ursprung oben links am Hauptbildschirm):
    {"type": "desktop",
     "screen":  {"x","y","w","h"},          ganzer Hauptbildschirm
     "visible": {"x","y","w","h"},          ohne Menüleiste und Dock
     "platforms": [{"id", "x1", "x2", "y", "wx", "ww"}]
                    sichtbare Stücke der Fenster-Oberkanten; wx/ww = ganzes Fenster
    }
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import threading

import AppKit
import Quartz
import websockets
from PyObjCTools import AppHelper

from . import config
from .activity import BreakTracker, idle_seconds, meeting_app
from .offline import HOST

log = logging.getLogger("desktop")

MIN_W = 80          # kleinere Fenster (Tooltips, Stage-Manager-Streifen) ignorieren
MIN_H = 40
MIN_SEGMENT = 24    # kürzere sichtbare Kantenstücke lohnen sich nicht zum Draufstellen


def screen_info() -> tuple[dict, dict]:
    """Hauptbildschirm und sichtbarer Bereich in CG-Koordinaten (y nach unten)."""
    main = AppKit.NSScreen.screens()[0]
    f, v = main.frame(), main.visibleFrame()
    h = f.size.height
    screen = {"x": f.origin.x, "y": 0.0, "w": f.size.width, "h": h}
    # Cocoa zählt y von unten, CG von oben
    visible = {"x": v.origin.x, "y": h - (v.origin.y + v.size.height), "w": v.size.width, "h": v.size.height}
    return screen, visible


def list_windows() -> list[dict]:
    """Normale App-Fenster (Ebene 0), vorderstes zuerst."""
    opts = Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements
    out = []
    for w in Quartz.CGWindowListCopyWindowInfo(opts, Quartz.kCGNullWindowID) or []:
        if w.get("kCGWindowLayer", 0) != 0 or float(w.get("kCGWindowAlpha", 1.0)) < 0.1:
            continue
        b = w["kCGWindowBounds"]
        x, y, width, height = float(b["X"]), float(b["Y"]), float(b["Width"]), float(b["Height"])
        if width < MIN_W or height < MIN_H:
            continue
        out.append({"id": int(w["kCGWindowNumber"]), "x": x, "y": y, "w": width, "h": height})
    return out


def subtract(segments: list[tuple[float, float]], a: float, b: float) -> list[tuple[float, float]]:
    out = []
    for s, e in segments:
        if b <= s or a >= e:
            out.append((s, e))
            continue
        if a > s:
            out.append((s, a))
        if b < e:
            out.append((b, e))
    return out


def platforms(windows: list[dict], screen: dict, visible: dict) -> list[dict]:
    """Sichtbare Teile der Oberkanten: was ein Fenster weiter vorne verdeckt, fällt weg."""
    left, right = screen["x"], screen["x"] + screen["w"]
    top_limit = visible["y"] + 34          # darüber hätte der Hund keinen Platz mehr
    bottom_limit = visible["y"] + visible["h"] - 8
    result = []
    for i, win in enumerate(windows):
        y = win["y"]
        if y < top_limit or y > bottom_limit:
            continue
        segs = [(max(left, win["x"]), min(right, win["x"] + win["w"]))]
        for front in windows[:i]:
            if front["y"] <= y < front["y"] + front["h"]:
                segs = subtract(segs, front["x"], front["x"] + front["w"])
        for s, e in segs:
            if e - s >= MIN_SEGMENT:
                # wx/ww: ganzes Fenster, damit der Hund Verschieben von Verdecken unterscheiden kann
                result.append({"id": win["id"], "x1": round(s, 1), "x2": round(e, 1), "y": round(y, 1),
                               "wx": round(win["x"], 1), "ww": round(win["w"], 1)})
    return result


def snapshot() -> dict:
    screen, visible = screen_info()
    return {
        "type": "desktop",
        "screen": screen,
        "visible": visible,
        "platforms": platforms(list_windows(), screen, visible),
    }


SELF_APPS = {"org.godotengine.godot", "org.godotengine.godot.mono"}


def front_app() -> str | None:
    """Bundle-ID der aktiven App, außer dem Hund selbst (Godot). Damit gibt der Hund den Fokus
    nach dem Chat/Klick an die App zurück, in der du vorher warst."""
    app = AppKit.NSWorkspace.sharedWorkspace().frontmostApplication()
    bid = app.bundleIdentifier() if app is not None else None
    if not bid or bid in SELF_APPS or (app.localizedName() or "") == "Godot":
        return None
    return str(bid)


class Toggle:
    """Ein/Aus-Schalter, der per Hotkey (Haupt-Thread) umgeschaltet wird."""

    def __init__(self, kind: str, enabled: bool, hotkey: str) -> None:
        self.kind = kind
        self.enabled = enabled
        self.hotkey = hotkey

    def message(self, changed: bool) -> str:
        return json.dumps({"type": self.kind, "enabled": self.enabled, "hotkey": self.hotkey,
                           "changed": changed})


async def serve(args: argparse.Namespace, toggles: list[Toggle], ready: dict) -> None:
    clients: set = set()
    last = ""
    front = ""
    cfg = config.load()
    detect_meetings = bool(cfg.get("sound", {}).get("mute_in_meetings", True))
    meeting = ""
    br = cfg.get("break", {})
    breaks = BreakTracker(float(br.get("after_min", 90)), float(br.get("pause_min", 5)),
                          float(br.get("repeat_min", 30))) if br.get("enabled", True) else None
    tick = 0

    def meeting_msg() -> str:
        return json.dumps({"type": "meeting", "active": bool(meeting), "app": meeting})

    def on_command(raw: str) -> None:
        """Befehle vom Hund (Rechtsklick-Menü): {"type": "toggle", "kind": "sound"}."""
        try:
            msg = json.loads(raw)
        except ValueError:
            return
        if msg.get("type") == "toggle":
            for t in toggles:
                if t.kind == msg.get("kind"):
                    t.enabled = not t.enabled if "enabled" not in msg else bool(msg["enabled"])
                    log.info("%s %s (Menü)", NAMES[t.kind], "AN" if t.enabled else "AUS")
                    toggled(t)

    async def handler(ws) -> None:
        clients.add(ws)
        log.info("Hund verbunden")
        try:
            for t in toggles:
                await ws.send(t.message(False))
            if last:
                await ws.send(last)
            if front:
                await ws.send(json.dumps({"type": "front", "bundle": front}))
            await ws.send(meeting_msg())
            async for raw in ws:
                on_command(raw)
        except websockets.ConnectionClosed:
            pass
        finally:
            clients.discard(ws)

    def toggled(t: Toggle) -> None:
        websockets.broadcast(clients, t.message(True))

    ready["loop"] = asyncio.get_running_loop()
    ready["toggled"] = toggled
    async with websockets.serve(handler, HOST, args.port):
        log.info("Desktop-Helper auf ws://%s:%d (alle %d ms)", HOST, args.port, args.interval)
        while True:
            try:
                msg = json.dumps(snapshot(), separators=(",", ":"))
            except Exception as exc:   # macOS-API zickt kurz, beim nächsten Takt neu
                log.warning("Fensterliste nicht lesbar: %s", exc)
                msg = last
            if msg != last:
                last = msg
                websockets.broadcast(clients, msg)
            app = front_app()
            if app and app != front:
                front = app
                websockets.broadcast(clients, json.dumps({"type": "front", "bundle": front}))
            tick += 1
            if tick % 4 == 0:   # alle ~2 s: Meeting und Pausen
                if detect_meetings:
                    try:
                        now_meeting = meeting_app()
                    except Exception:
                        now_meeting = meeting
                    if now_meeting != meeting:
                        meeting = now_meeting
                        log.info("Meeting %s", f"aktiv ({meeting}): Ton aus" if meeting else "vorbei")
                        websockets.broadcast(clients, meeting_msg())
                if breaks is not None and breaks.poll(idle_seconds()):
                    log.info("Pausen-Erinnerung")
                    websockets.broadcast(clients, json.dumps({"type": "break_reminder"}))
            await asyncio.sleep(args.interval / 1000)


def parse_hotkey(text: str):
    """"ctrl+alt+cmd+g" -> (VirtualKey, ModifierMask) für quickmachotkey."""
    from quickmachotkey import constants as k

    mods = {"ctrl": k.controlKey, "control": k.controlKey, "alt": k.optionKey, "opt": k.optionKey,
            "option": k.optionKey, "cmd": k.cmdKey, "command": k.cmdKey, "shift": k.shiftKey}
    mask = 0
    key = None
    for part in [p.strip().lower() for p in text.split("+") if p.strip()]:
        if part in mods:
            mask |= mods[part]
        elif len(part) == 1 and part.isalnum():
            key = getattr(k, f"kVK_ANSI_{part.upper()}")
        elif part == "space":
            key = k.kVK_Space
        elif part.startswith("f") and part[1:].isdigit():
            key = getattr(k, f"kVK_F{int(part[1:])}")
        else:
            raise ValueError(f"unbekannte Taste '{part}'")
    if key is None or mask == 0:
        raise ValueError("Hotkey braucht mindestens eine Sondertaste und eine Taste")
    return key, mask


NAMES = {"shortcuts": "App-Gesten", "sensors": "Kamera und Mikrofon", "sound": "Ton", "diag": "Diagnose"}


def register_hotkey(t: Toggle, ready: dict) -> bool:
    try:
        from quickmachotkey import quickHotKey

        vkey, mask = parse_hotkey(t.hotkey)
    except Exception as exc:
        log.error("Hotkey '%s' nicht nutzbar: %s", t.hotkey, exc)
        return False

    def toggle() -> None:
        t.enabled = not t.enabled
        log.info("%s %s", NAMES[t.kind], "AN" if t.enabled else "AUS")
        loop = ready.get("loop")
        if loop is not None:
            loop.call_soon_threadsafe(ready["toggled"], t)

    toggle.__name__ = f"toggle_{t.kind}"
    ready[f"hotkey_{t.kind}"] = quickHotKey(virtualKey=vkey, modifierMask=mask)(toggle)   # Referenz halten
    return True


def main() -> None:
    parser = argparse.ArgumentParser(description="Fensterkanten und Hotkey für den Desktop-Hund")
    parser.add_argument("--port", type=int, default=8766)
    parser.add_argument("--interval", type=int, default=500, help="Millisekunden zwischen zwei Abfragen")
    parser.add_argument("--print", action="store_true", help="einmal ausgeben und beenden")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s [desktop] %(message)s", datefmt="%H:%M:%S")

    if args.print:
        print(json.dumps(snapshot(), indent=1))
        return

    cfg = config.load()
    sc, se, so = cfg.get("shortcuts", {}), cfg.get("sensors", {}), cfg.get("sound", {})
    dg = cfg.get("diagnose", {})
    toggles = [
        Toggle("shortcuts", bool(sc.get("enabled", True)), str(sc.get("hotkey", "ctrl+alt+cmd+g"))),
        Toggle("sensors", bool(se.get("enabled", True)), str(se.get("hotkey", "ctrl+alt+cmd+m"))),
        Toggle("sound", bool(so.get("enabled", True)), str(so.get("hotkey", "ctrl+alt+cmd+s"))),
        Toggle("diag", bool(dg.get("enabled", False)), str(dg.get("hotkey", "ctrl+alt+cmd+d"))),
    ]
    ready: dict = {}

    def run_server() -> None:
        try:
            asyncio.run(serve(args, toggles, ready))
        except Exception:
            log.exception("Server beendet")
        AppHelper.callAfter(AppHelper.stopEventLoop)

    threading.Thread(target=run_server, daemon=True).start()

    # Haupt-Thread: macOS-Event-Loop, damit der Hotkey ankommt (ohne Dock-Symbol)
    app = AppKit.NSApplication.sharedApplication()
    app.setActivationPolicy_(AppKit.NSApplicationActivationPolicyAccessory)
    for t in toggles:
        if register_hotkey(t, ready):
            log.info("Hotkey %s schaltet %s an/aus (jetzt %s)", t.hotkey, NAMES[t.kind],
                     "AN" if t.enabled else "AUS")
    AppHelper.runEventLoop(installInterrupt=True)


if __name__ == "__main__":
    main()
