"""Erkennt einen in der Luft gezeichneten Kreis mit dem Zeigefinger (Trick "Rolle").

Eingabe pro Bild: Position der Zeigefingerspitze (MediaPipe-Landmark 8, normiert 0..1) und
die Handgröße (Handgelenk bis Mittelfinger-Grundgelenk). Ein Kreis gilt, wenn sich die
Fingerspitze innerhalb von ~2,5 s mindestens ~290° in eine Richtung um ihren Mittelpunkt dreht,
mit ausreichend großem und halbwegs gleichmäßigem Radius.

`moving` sagt, ob der Finger gerade deutlich bewegt wird: dann wird Pointing_Up (Outlook)
unterdrückt. Outlook kommt also nur bei ruhig gehaltenem Finger.
"""

from __future__ import annotations

import math
from collections import deque

WINDOW_S = 3.0
MIN_POINTS = 12
MIN_TURN = math.radians(400)      # gut eine volle Runde, sonst lösen normale Handbewegungen aus
MOVE_WINDOW_S = 0.5


class CircleDetector:
    def __init__(self, min_radius_hand: float = 0.22, still_speed_hand: float = 0.9) -> None:
        self.points: deque = deque()          # (t, x, y)
        self.hand = 0.15
        self.min_radius_hand = min_radius_hand
        self.still_speed_hand = still_speed_hand   # Handgrößen pro Sekunde
        self.moving = False
        self.progress = 0.0          # 0..1 = Anteil der nötigen Drehung (Diagnose)
        self.why = "keine Hand"

    def update(self, tip: tuple[float, float] | None, hand_size: float | None, t: float) -> bool:
        if tip is None:
            self.points.clear()
            self.moving = False
            self.progress = 0.0
            self.why = "kein Zeigefinger"
            return False
        if hand_size:
            self.hand = 0.8 * self.hand + 0.2 * hand_size
        self.points.append((t, tip[0], tip[1]))
        while self.points and t - self.points[0][0] > WINDOW_S:
            self.points.popleft()
        self.moving = self._speed(t) > self.still_speed_hand * self.hand
        if self._is_circle():
            self.points.clear()
            return True
        return False

    def _speed(self, t: float) -> float:
        recent = [p for p in self.points if t - p[0] <= MOVE_WINDOW_S]
        if len(recent) < 2:
            return 0.0
        dist = sum(math.dist(a[1:], b[1:]) for a, b in zip(recent, recent[1:]))
        span = recent[-1][0] - recent[0][0]
        return dist / span if span > 0 else 0.0

    def _is_circle(self) -> bool:
        pts = list(self.points)
        self.progress = 0.0
        if len(pts) < MIN_POINTS:
            self.why = "sammelt Punkte"
            return False
        cx = sum(p[1] for p in pts) / len(pts)
        cy = sum(p[2] for p in pts) / len(pts)
        # Bahn muss flächig sein (Kreis), keine Linie (Wischen): Verhältnis der Hauptachsen
        sxx = sum((p[1] - cx) ** 2 for p in pts) / len(pts)
        syy = sum((p[2] - cy) ** 2 for p in pts) / len(pts)
        sxy = sum((p[1] - cx) * (p[2] - cy) for p in pts) / len(pts)
        tr, det = sxx + syy, sxx * syy - sxy * sxy
        disc = math.sqrt(max(0.0, tr * tr / 4 - det))
        major, minor = tr / 2 + disc, tr / 2 - disc
        if major <= 0 or minor / major < 0.25:
            self.why = "Linie, kein Kreis"
            return False
        radii = [math.hypot(p[1] - cx, p[2] - cy) for p in pts]
        r = sum(radii) / len(radii)
        if r < max(0.02, self.min_radius_hand * self.hand):
            self.why = "Kreis zu klein"
            return False
        spread = math.sqrt(sum((x - r) ** 2 for x in radii) / len(radii)) / r
        if spread > 0.5:
            self.why = "zu unrund"
            return False
        turn = 0.0
        prev = math.atan2(pts[0][2] - cy, pts[0][1] - cx)
        for p in pts[1:]:
            a = math.atan2(p[2] - cy, p[1] - cx)
            d = (a - prev + math.pi) % (2 * math.pi) - math.pi
            turn += d
            prev = a
        self.progress = min(1.0, abs(turn) / MIN_TURN)
        self.why = "dreht %d°" % round(math.degrees(abs(turn)))
        return abs(turn) >= MIN_TURN
