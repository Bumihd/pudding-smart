"""Test-Helfer ohne Kamera: startet einen WebSocket-Server und schickt Events von Hand.

  uv run python tools/send_event.py              # interaktiv: Label eintippen (Shortcuts echt!)
  uv run python tools/send_event.py --demo       # alle Events im 8s-Takt durchspielen; Shortcuts
                                                 # werden dabei nur vorgespielt, keine App geht auf

Nicht gleichzeitig mit dem echten Vision-Service starten (gleicher Port).
"""

from __future__ import annotations

import argparse
import asyncio
import json
import sys
import time

import websockets

GESTURES = ["Thumb_Up", "Thumb_Down", "Open_Palm", "Closed_Fist", "Victory", "ILoveYou", "Pointing_Up"]
OBJECTS = ["cup", "cell phone", "banana", "scissors", "cat", "pizza", "person"]
clients: set = set()


async def handler(ws):
    clients.add(ws)
    print(f"Client verbunden ({len(clients)})")
    try:
        async for _ in ws:
            pass
    except websockets.ConnectionClosed:
        pass
    finally:
        clients.discard(ws)


def send(label: str, demo: bool = False) -> None:
    kind = "gesture" if label in GESTURES else "object"
    event = {"type": kind, "label": label, "confidence": 1.0, "ts": time.time()}
    if demo:
        event["demo"] = True   # Hund spielt Shortcuts nur vor, öffnet keine Apps
    msg = json.dumps(event)
    websockets.broadcast(clients, msg)
    print("->", msg)


async def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=8765)
    p.add_argument("--demo", action="store_true")
    args = p.parse_args()
    async with websockets.serve(handler, "127.0.0.1", args.port):
        print(f"ws://127.0.0.1:{args.port}  Labels: {', '.join(GESTURES + OBJECTS)}")
        if args.demo:
            while True:
                for label in GESTURES + OBJECTS:
                    send(label, demo=True)
                    await asyncio.sleep(8)
        loop = asyncio.get_running_loop()
        while True:
            line = (await loop.run_in_executor(None, sys.stdin.readline)).strip()
            if line:
                send(line)


if __name__ == "__main__":
    asyncio.run(main())
