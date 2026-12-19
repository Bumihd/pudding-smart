"""Meeting-Erkennung (Mikrofon in Benutzung) und Pausen-Zähler für den Desktop-Helper.

Meeting: macOS (CoreAudio, ab macOS 14) meldet pro Prozess, ob er gerade aufnimmt. Nimmt ein
fremdes Programm auf (Teams, Zoom, Webex, FaceTime …), gilt ein Meeting als aktiv und Pudding ist
stumm. Puddings eigene Wort-Erkennung zählt nicht (gleiche Prozessfamilie wie der Helper).

Pausen: Leerlaufzeit von Maus/Tastatur (Quartz). Ab `pause_min` ohne Eingabe gilt eine Pause.
"""

from __future__ import annotations

import ctypes
import ctypes.util
import os
import struct
import subprocess
import time

_ca = None


def _fourcc(s: str) -> int:
    return struct.unpack(">I", s.encode())[0]


class _Addr(ctypes.Structure):
    _fields_ = [("sel", ctypes.c_uint32), ("scope", ctypes.c_uint32), ("elem", ctypes.c_uint32)]


def _get(obj: int, sel: str, ctype) -> list:
    global _ca
    if _ca is None:
        _ca = ctypes.CDLL(ctypes.util.find_library("CoreAudio"))
    addr = _Addr(_fourcc(sel), _fourcc("glob"), 0)
    size = ctypes.c_uint32(0)
    if _ca.AudioObjectGetPropertyDataSize(obj, ctypes.byref(addr), 0, None, ctypes.byref(size)):
        return []
    n = size.value // ctypes.sizeof(ctype)
    if n == 0:
        return []
    buf = (ctype * n)()
    if _ca.AudioObjectGetPropertyData(obj, ctypes.byref(addr), 0, None, ctypes.byref(size), buf):
        return []
    return list(buf)


def recording_pids() -> list[int]:
    """PIDs aller Prozesse, die gerade vom Mikrofon aufnehmen."""
    pids = []
    for obj in _get(1, "prs#", ctypes.c_uint32):          # kAudioHardwarePropertyProcessObjectList
        running = _get(obj, "piri", ctypes.c_uint32)       # kAudioProcessPropertyIsRunningInput
        if running and running[0]:
            pid = _get(obj, "ppid", ctypes.c_int32)        # kAudioProcessPropertyPID
            if pid:
                pids.append(int(pid[0]))
    return pids


def _parents() -> dict[int, int]:
    out = subprocess.run(["ps", "-A", "-o", "pid=,ppid="], capture_output=True, text=True).stdout
    table = {}
    for line in out.split("\n"):
        parts = line.split()
        if len(parts) == 2:
            table[int(parts[0])] = int(parts[1])
    return table


def _app_name(pid: int) -> str:
    out = subprocess.run(["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    name = out.split("/")[-1] or str(pid)
    if ".app/" in out:
        name = out.split(".app/")[0].split("/")[-1]
    return name


def meeting_app() -> str:
    """Name eines fremden Programms, das gerade aufnimmt, sonst "". """
    pids = recording_pids()
    if not pids:
        return ""
    family_root = os.getppid()          # uv run → dessen Eltern = start.sh
    parents = _parents()
    family_root = parents.get(family_root, family_root)
    for pid in pids:
        p, own = pid, False
        for _ in range(12):             # Prozesskette hoch: gehört er zu Pudding?
            if p in (os.getpid(), family_root):
                own = True
                break
            p = parents.get(p, 1)
            if p <= 1:
                break
        if not own:
            return _app_name(pid)
    return ""


def idle_seconds() -> float:
    import Quartz

    return float(Quartz.CGEventSourceSecondsSinceLastEventType(
        Quartz.kCGEventSourceStateCombinedSessionState, Quartz.kCGAnyInputEventType))


class BreakTracker:
    """Meldet, wenn du `after_min` Minuten ohne Pause (≥ pause_min ohne Eingabe) gearbeitet hast."""

    def __init__(self, after_min: float = 90, pause_min: float = 5, repeat_min: float = 30) -> None:
        self.after = after_min * 60
        self.pause = pause_min * 60
        self.repeat = repeat_min * 60
        self.active_since = time.monotonic()
        self.next_due = self.after

    def poll(self, idle: float | None = None) -> bool:
        idle = idle_seconds() if idle is None else idle
        now = time.monotonic()
        if idle >= self.pause:
            self.active_since = now      # Pause läuft: Zähler startet neu, sobald es weitergeht
            self.next_due = self.after
            return False
        if now - self.active_since >= self.next_due:
            self.next_due += self.repeat
            return True
        return False
