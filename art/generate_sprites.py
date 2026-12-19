# /// script
# requires-python = ">=3.10"
# dependencies = ["pillow>=10"]
# ///
"""Erzeugt die Pixel-Sprites des gelben Hundes (32x32) als PNG.

    uv run art/generate_sprites.py

Ausgabe:
    pet/sprites/<state>_<n>.png   einzelne Frames, 32x32, transparent, Hund schaut nach rechts,
                                  Pfoten stehen auf Zeile 29 (Kontur auf Zeile 30)
    pet/sprites/animations.json   pro State: Abspielfolge [[frame, dauer_ms], ...] und floor_row
                                  (Konturzeile direkt über dem Boden bzw. der Fensterkante;
                                  30 im Stand, 23 beim Sitzen auf der Kante mit baumelnden Beinen)
    art/preview.png               Übersicht aller Frames (8x vergrößert)
    art/preview/<state>.gif       animierte Vorschau

Zum Ersetzen in Aseprite einfach die PNGs überschreiben (gleicher Name, 32x32). Die
Reihenfolge und Dauer der Frames steht in animations.json. Achtung: Ein erneuter Lauf dieses
Scripts überschreibt die PNGs.

Der Hund wird nicht als Bild skaliert, sondern aus Ellipsen aufgebaut, deren Geometrie für
Squash & Stretch, Kopfneigung usw. transformiert wird. So bleiben die Pixel sauber.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass, replace
from pathlib import Path

from PIL import Image, ImageDraw

ART = Path(__file__).resolve().parent
OUT = ART.parent / "pet" / "sprites"
S = 32
ANCHOR = (18.0, 30.0)   # Bodenlinie unter den Pfoten, Mitte des Hundes
FLOOR_ROW = 30          # Konturzeile direkt über der Bodenlinie
PERCH_ROW = 23          # beim Sitzen auf der Kante: Kontur des Hinterteils über der Kante

# Warme Palette, keine reinen Schwarztöne
C = {
    "out": (112, 62, 30, 255),
    "body": (255, 207, 82, 255),
    "shade": (238, 168, 52, 255),
    "light": (255, 238, 168, 255),
    "ear": (226, 146, 48, 255),
    "eye": (78, 42, 36, 255),
    "hi": (255, 255, 250, 255),
    "nose": (110, 58, 46, 255),
    "blush": (255, 146, 150, 255),
    "tongue": (240, 108, 124, 255),
    "shadow": (96, 60, 24, 64),
    "tear": (124, 196, 255, 255),
    "anger": (232, 72, 64, 255),
    "z": (128, 140, 228, 255),
    "sweat": (164, 214, 255, 255),
    "app": (86, 156, 236, 255),
    "bone": (250, 244, 226, 255),
    "bone_sh": (214, 200, 170, 255),
    "ball": (232, 72, 64, 255),
    "ball_hi": (255, 150, 140, 255),
    "rainbow": [(232, 72, 64, 255), (246, 150, 52, 255), (250, 214, 64, 255),
                (110, 196, 90, 255), (86, 156, 236, 255), (150, 100, 210, 255)],
    "app_bar": (232, 240, 252, 255),
    "puff": (236, 236, 244, 255),
}


@dataclass(frozen=True)
class Pose:
    pose: str = "stand"       # stand | sit | lie
    sx: float = 1.0           # Squash & Stretch (um die Bodenmitte)
    sy: float = 1.0
    lift: float = 0.0         # ganzer Hund in der Luft
    bob: float = 0.0          # Körper hoch, Pfoten bleiben am Boden
    dx: float = 0.0           # Zittern
    legs: object = 0          # Laufphase 0-3 oder "tuck"
    tilt: float = 0.0         # Kopfneigung in Grad (+ = nach rechts unten)
    head_dy: float = 0.0
    ears: str = "flop"        # flop | up | back | droop
    ear_dy: float = 0.0       # Ohren wippen
    eyes: str = "open"        # open | blink | half | closed | happy | sparkle | wide | sad | jealous
    tail: float = 50.0        # Winkel in Grad: 0 = waagrecht nach hinten, 90 = senkrecht
    tail_len: float = 5.2
    tongue: bool = False
    blush: int = 1            # 0 | 1 | 2
    tear: int = 0
    anger: int = 0
    sweat: bool = False
    z: int = 0
    paws: float = 0.0         # Sitz: Pfoten-Wippen
    breathe: float = 0.0
    swing: float = 0.0        # Kante: Beine baumeln (-1 .. 1)
    mouth: str = ""           # "" | "o" (erschrocken offen)
    shadow: bool = True       # in der Luft kein Schatten
    carry: object = False     # True = App-Fenster, "bone" = Knochen, "ball" = Ball im Maul
    shake: int = 0            # 1-2: Schüttel-Striche links und rechts
    bark: int = 0             # 1-2: Bell-Striche vor der Schnauze
    puff: bool = False        # Schmoll-Wölkchen an der Nase
    paws_down: bool = False   # Sitz: Vorderpfoten am Boden statt Betteln


class Canvas:
    def __init__(self) -> None:
        self.img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        self.px = self.img.load()

    def put(self, x: float, y: float, col) -> None:
        x, y = int(round(x)), int(round(y))
        if 0 <= x < S and 0 <= y < S:
            self.px[x, y] = col

    def rect(self, x: float, y: float, w: int, h: int, col) -> None:
        x, y = int(round(x)), int(round(y))
        for yy in range(max(0, y), min(S, y + h)):
            for xx in range(max(0, x), min(S, x + w)):
                self.px[xx, yy] = col

    def ellipse(self, cx: float, cy: float, rx: float, ry: float, col) -> None:
        for y in range(max(0, int(cy - ry) - 1), min(S, int(cy + ry) + 2)):
            for x in range(max(0, int(cx - rx) - 1), min(S, int(cx + rx) + 2)):
                dx = (x + 0.5 - cx) / rx
                dy = (y + 0.5 - cy) / ry
                if dx * dx + dy * dy <= 1.0:
                    self.px[x, y] = col

    def ring_ellipse(self, cx, cy, rx, ry, col) -> None:
        """Ellipse mit eigener Kontur (für Kopf, Ohren, Pfoten vor dem Körper)."""
        self.ellipse(cx, cy, rx + 1.0, ry + 1.0, C["out"])
        self.ellipse(cx, cy, rx, ry, col)

    def outline(self) -> None:
        src = self.img.copy().load()
        for y in range(S):
            for x in range(S):
                if src[x, y][3] > 0:
                    continue
                for nx, ny in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                    if 0 <= nx < S and 0 <= ny < S and src[nx, ny][3] > 0:
                        self.px[x, y] = C["out"]
                        break


class Dog:
    """Zeichnet einen Frame aus einer Pose."""

    def __init__(self, p: Pose) -> None:
        self.p = p
        self.c = Canvas()

    # Geometrie-Transformation: Squash & Stretch um die Bodenmitte, dann Sprunghöhe
    def pt(self, x: float, y: float) -> tuple[float, float]:
        ax, ay = ANCHOR
        return ax + (x - ax) * self.p.sx + self.p.dx, ay + (y - ay) * self.p.sy - self.p.lift

    def rad(self, rx: float, ry: float) -> tuple[float, float]:
        return rx * self.p.sx, ry * self.p.sy

    def head_pt(self, hx: float, hy: float, ox: float, oy: float) -> tuple[float, float]:
        a = math.radians(self.p.tilt)
        rx = ox * math.cos(a) - oy * math.sin(a)
        ry = ox * math.sin(a) + oy * math.cos(a)
        return self.pt(hx + rx, hy + ry)

    def render(self) -> Image.Image:
        p, c = self.p, self.c
        if p.pose == "sit":
            head = self._sit()
        elif p.pose == "perch":
            head = self._perch()
        elif p.pose == "lie":
            head = self._lie()
        else:
            head = self._stand()
        self._head(*head)
        if p.pose == "sit":
            self._sit_paws()
        elif p.pose == "lie":
            self._lie_paws()
        c.outline()
        self._effects(*head)
        return self._with_shadow()

    # ---- Körperhaltungen -------------------------------------------------------------
    def _stand(self) -> tuple[float, float]:
        p, c = self.p, self.c
        by = 24.6 - p.bob
        self._tail(7.2, 22.8 - p.bob)
        legs = [  # (x, Gruppe, fern)
            (9.4, "B", True), (15.4, "A", True), (6.8, "A", False), (17.6, "B", False),
        ]
        for far in (True, False):
            if not far:
                bx, byy = self.pt(12.6, by)
                rx, ry = self.rad(7.0, 4.4)
                c.ellipse(bx, byy, rx, ry, C["body"])
                lx, ly = self.pt(13.4, by + 1.6)
                c.ellipse(lx, ly, *self.rad(4.4, 2.0), C["light"])    # Bauch
            for x, group, is_far in legs:
                if is_far != far:
                    continue
                self._leg(x, group, by, C["shade"] if far else C["body"])
        return 19.0, 15.4 - p.bob + p.head_dy

    def _leg(self, x: float, group: str, body_y: float, col) -> None:
        p, c = self.p, self.c
        lifted = False
        shift = 0.0
        if isinstance(p.legs, int) and p.legs in (1, 3):
            moving = "A" if p.legs == 1 else "B"
            lifted = group == moving
            shift = 1.0 if lifted else -0.6
        tx, ty = self.pt(x + shift, body_y + 1.8)
        _, gy = self.pt(x, 30.0)
        bottom = gy - (1.0 if lifted else 0.0)
        if p.legs == "tuck":
            bottom = ty + 2.0
        elif p.legs in ("spread", "spread2"):
            # in der Luft: Beine weg vom Körper, abwechselnd strampeln
            front = x > 12.0
            kick = 1.0 if (p.legs == "spread") == (group == "A") else -1.0
            tx += (1.4 if front else -1.4) + kick * 0.6
            bottom = ty + 3.0 + (0.8 if kick > 0 else 0.0)
        top = int(round(ty))
        h = max(1, int(round(bottom)) - top)
        c.rect(tx, top, 2, h, col)
        if col == C["body"]:
            c.rect(tx, top + h - 1, 2, 1, C["light"])                 # Pfötchen

    def _sit(self) -> tuple[float, float]:
        p, c = self.p, self.c
        self._tail(8.6, 27.4)
        c.ellipse(*self.pt(12.6, 26.6), *self.rad(5.0, 3.2), C["body"])      # Hinterteil
        c.ellipse(*self.pt(14.6, 22.6 - p.breathe), *self.rad(4.8, 5.6), C["body"])  # Oberkörper
        c.ellipse(*self.pt(16.0, 24.2), *self.rad(2.4, 3.4), C["light"])
        c.ellipse(*self.pt(10.4, 29.0), *self.rad(2.8, 1.2), C["body"])      # Hinterpfote
        c.rect(*self.pt(11.0, 29.0), 2, 1, C["light"])
        return 17.6, 13.2 + p.head_dy

    def _perch(self) -> tuple[float, float]:
        """Sitzt auf einer Kante und lässt die Beine nach vorn hinunter baumeln.
        Die Kante liegt unter dem Hinterteil (Zeile PERCH_ROW), die Beine hängen darunter."""
        p, c = self.p, self.c
        up = 30.0 - PERCH_ROW
        self._tail(7.6, 27.2 - up - 0.6)
        sw = p.swing
        # hintere Beine (fern), dann vorne
        for x, phase, col in ((12.0, -sw, C["shade"]), (17.2, sw, C["shade"])):
            self._dangle_leg(x, 27.0 - up, phase, col)
        c.ellipse(*self.pt(12.4, 26.4 - up), *self.rad(5.2, 3.0), C["body"])       # Hinterteil
        c.ellipse(*self.pt(15.0, 22.2 - up - p.breathe), *self.rad(4.8, 5.4), C["body"])
        c.ellipse(*self.pt(16.4, 23.8 - up), *self.rad(2.4, 3.2), C["light"])
        for x, phase in ((14.2, sw), (19.4, -sw)):
            self._dangle_leg(x, 26.6 - up, phase, C["body"])
        return 17.8, 12.8 - up + p.head_dy

    def _dangle_leg(self, x: float, top_y: float, phase: float, col) -> None:
        c = self.c
        length = 8
        for i in range(length):
            off = phase * (i / (length - 1)) * 2.0
            c.rect(*self.pt(x + off, top_y + i), 2, 1, col)
        fx, fy = self.pt(x + phase * 2.0, top_y + length)
        c.rect(fx, fy - 1, 2, 1, C["light"] if col == C["body"] else col)

    def _sit_paws(self) -> None:
        p, c = self.p, self.c
        if p.paws_down:
            for x, col in ((16.4, C["shade"]), (18.8, C["body"])):
                tx, ty = self.pt(x, 24.0)
                _, gy = self.pt(x, 30.0)
                c.rect(tx, ty, 2, int(round(gy - ty)), col)
                c.rect(tx, gy - 1, 2, 1, C["light"])
            return
        c.ring_ellipse(*self.pt(20.4, 21.6 - p.paws), *self.rad(1.6, 1.3), C["light"])
        c.ring_ellipse(*self.pt(18.4, 22.4 - p.paws * 0.5), *self.rad(1.6, 1.3), C["light"])

    def _lie(self) -> tuple[float, float]:
        p, c = self.p, self.c
        self._tail(8.0, 27.2)
        c.ellipse(*self.pt(10.4, 28.2), *self.rad(2.6, 1.2), C["shade"])     # Hinterbein
        c.ellipse(*self.pt(14.6, 26.0 - p.breathe * 0.5), *self.rad(8.0, 3.4 + p.breathe), C["body"])
        c.ellipse(*self.pt(14.0, 28.0), *self.rad(5.0, 1.4), C["light"])
        return 19.2, 20.4 + p.head_dy

    def _lie_paws(self) -> None:
        c = self.c
        c.ring_ellipse(*self.pt(25.0, 28.2), *self.rad(2.3, 1.1), C["light"])

    def _tail(self, x: float, y: float) -> None:
        p, c = self.p, self.c
        a = math.radians(p.tail)
        steps = 8
        for i in range(steps + 1):
            t = i / steps
            # leichte Krümmung nach oben, wirkt fröhlicher
            ang = a + 0.35 * t
            tx = x - math.cos(ang) * p.tail_len * t
            ty = y - math.sin(ang) * p.tail_len * t
            r = 1.25 - 0.35 * t
            col = C["light"] if t > 0.8 else C["body"]
            c.ellipse(*self.pt(tx, ty), *self.rad(r, r), col)

    # ---- Kopf ------------------------------------------------------------------------
    def _head(self, hx: float, hy: float) -> None:
        p, c = self.p, self.c
        hp = lambda ox, oy: self.head_pt(hx, hy, ox, oy)  # noqa: E731

        c.ring_ellipse(*hp(0, 0), *self.rad(8.2, 7.1), C["body"])
        c.ellipse(*hp(-2.2, -4.4), *self.rad(3.0, 1.2), C["light"])          # Glanz
        c.ellipse(*hp(0.6, 3.5), *self.rad(2.9, 1.9), C["light"])            # Schnauze

        ear = {
            "flop": ((-8.0, 1.6), (8.0, 1.6), 2.0, 4.2),
            "droop": ((-7.8, 3.4), (7.8, 3.4), 1.9, 4.6),
            "up": ((-7.2, -4.4), (7.2, -4.4), 2.0, 3.2),
            "back": ((-8.2, -1.0), (8.2, -1.0), 1.5, 2.8),
        }[p.ears]
        (lx, ly), (rx, ry), erx, ery = ear
        c.ring_ellipse(*hp(lx, ly + p.ear_dy), *self.rad(erx, ery + p.ear_dy * 0.3), C["ear"])
        c.ring_ellipse(*hp(rx, ry + p.ear_dy), *self.rad(erx, ery + p.ear_dy * 0.3), C["ear"])

        # Bäckchen
        if p.blush:
            for ox in (-4.9, 5.9):
                bx, by = hp(ox, 2.9)
                c.rect(bx - 1, by, 2 + (p.blush - 1), 1, C["blush"])
                if p.blush > 1:
                    c.rect(bx - 1, by + 1, 2, 1, C["blush"])

        # Nase und Mäulchen
        nx, ny = hp(0.6, 2.1)
        c.rect(nx - 1, ny, 2, 1, C["nose"])
        mx, my = int(round(nx)), int(round(ny))
        if p.mouth == "bark":
            c.rect(mx - 1, my + 1, 3, 2, C["out"])
            c.rect(mx - 1, my + 2, 2, 1, C["tongue"])
        elif p.mouth == "o":
            c.rect(mx - 1, my + 1, 2, 2, C["out"])
            c.put(mx - 1, my + 2, C["tongue"])
        elif p.tongue:
            c.rect(mx - 1, my + 2, 2, 2, C["tongue"])
            c.put(mx - 2, my + 1, C["out"])
            c.put(mx + 1, my + 1, C["out"])
        else:
            c.put(mx - 2, my + 1, C["out"])
            c.put(mx - 1, my + 2, C["out"])
            c.put(mx, my + 2, C["out"])
            c.put(mx + 1, my + 1, C["out"])

        for ox in (-3.4, 3.6):
            ex, ey = hp(ox, -0.4)
            self._eye(int(round(ex)) - 1, int(round(ey)) - 2, left=ox < 0)

    def _eye(self, x: int, y: int, left: bool = True) -> None:
        """Großes Auge 3x4, linke obere Ecke (x, y), mit Lichtpunkt."""
        c, e = self.c, self.p.eyes
        if e == "squeeze":                                  # > <  zusammengekniffen
            for dy, dx in ((0, 0), (1, 1), (2, 2), (3, 1), (4, 0)):
                c.put(x + (dx if left else 2 - dx), y + dy - 0.5, C["eye"])
            return
        if e in ("open", "sparkle", "sad", "wide"):
            c.rect(x, y, 3, 4, C["eye"])
            c.rect(x, y, 2, 2, C["hi"]) if e == "sparkle" else c.put(x, y, C["hi"])
            c.put(x + 2, y + 3, C["light"])                 # zweiter, kleiner Glanz
            if e == "sad":
                c.put(x + 2, y + 2, C["hi"])
                c.rect(x, y + 4, 3, 1, C["shade"])          # Unterlid, feucht
            if e == "wide":
                c.put(x, y - 2, C["out"])                   # hochgezogene Brauen
                c.put(x + 2, y - 2, C["out"])
        elif e == "half":
            c.rect(x, y + 2, 3, 2, C["eye"])
            c.rect(x, y + 1, 3, 1, C["out"])
            c.put(x, y + 2, C["hi"])
        elif e == "blink":
            c.rect(x, y + 3, 3, 1, C["out"])
        elif e == "closed":
            c.put(x, y + 2, C["eye"])
            c.put(x + 1, y + 3, C["eye"])
            c.put(x + 2, y + 2, C["eye"])
        elif e == "happy":
            c.put(x, y + 3, C["eye"])
            c.put(x + 1, y + 2, C["eye"])
            c.put(x + 2, y + 3, C["eye"])
        elif e == "jealous":
            c.rect(x - 1, y + 1, 4, 1, C["out"])            # schwerer Lidstrich
            c.rect(x, y + 2, 3, 2, C["eye"])
            c.put(x + 2, y + 2, C["hi"])                    # Seitenblick

    # ---- Effekte ---------------------------------------------------------------------
    def _effects(self, hx: float, hy: float) -> None:
        p, c = self.p, self.c
        hp = lambda ox, oy: self.head_pt(hx, hy, ox, oy)  # noqa: E731
        if p.tear:
            tx, ty = hp(-3.0, 2.2 + p.tear)
            c.put(tx - 1, ty, C["tear"])
            c.put(tx - 1, ty + 1, C["tear"])
        if p.sweat:
            sx, sy = hp(8.6, -5.0)
            c.put(sx, sy, C["sweat"])
            c.rect(sx - 0.5, sy + 1, 2, 2, C["sweat"])
            c.put(sx - 0.5, sy + 1, C["hi"])
        if p.anger:
            ax, ay = hp(7.0, -8.0)
            ax, ay = int(round(ax)), int(round(ay))
            size = 3 if p.anger == 1 else 5
            for i in range(size):
                c.put(ax + i - size // 2, ay + i - size // 2, C["anger"])
                c.put(ax + size // 2 - i, ay + i - size // 2, C["anger"])
        if p.carry == "bone":
            ax, ay = hp(3.6, 4.4)
            draw_bone(c, int(round(ax)), int(round(ay)))
        elif p.carry == "ball":
            ax, ay = hp(4.6, 4.0)
            draw_ball(c, int(round(ax)), int(round(ay)))
        elif p.carry:
            ax, ay = hp(4.2, 3.6)
            ax, ay = int(round(ax)), int(round(ay))
            c.rect(ax - 1, ay - 1, 7, 6, C["out"])          # Mini-App-Fenster im Maul
            c.rect(ax, ay, 5, 4, C["app"])
            c.rect(ax, ay, 5, 1, C["app_bar"])
            c.put(ax + 4, ay, C["anger"])
        if p.bark:
            bx, by = hp(9.6, 1.0)
            bx, by = int(round(bx)), int(round(by))
            for i in range(p.bark + 1):
                c.put(bx + 1 + i, by - 2 - i, C["out"])     # Bell-Striche
                c.put(bx + 2 + i, by + i * 0, C["out"])
                c.put(bx + 1 + i, by + 2 + i, C["out"])
        if p.shake:
            for side in (-1, 1):
                x0 = 3 if side < 0 else 27
                for k in range(p.shake + 1):
                    c.put(x0 + side * k, 18 + k * 3, C["out"])
                    c.put(x0 + side * k, 19 + k * 3, C["out"])
        if p.puff:
            fx, fy = hp(9.0, 0.0)
            fx, fy = int(round(fx)), int(round(fy))
            c.rect(fx, fy, 2, 2, C["puff"])
            c.put(fx + 2, fy - 1, C["puff"])
        if p.z >= 1:
            zx, zy = hp(2.5, -8.0)
            self._z(zx, zy, small=False)
        if p.z >= 2:
            zx, zy = hp(6.0, -13.0)
            self._z(zx, zy, small=False)

    def _z(self, x: float, y: float, small: bool) -> None:
        c = self.c
        x, y = int(round(x)), int(round(y))
        if small:
            for dx, dy in ((0, 0), (1, 0), (2, 0), (1, 1), (0, 2), (1, 2), (2, 2)):
                c.put(x + dx, y + dy, C["z"])
        else:
            c.rect(x, y, 4, 1, C["z"])
            c.put(x + 2, y + 1, C["z"])
            c.put(x + 1, y + 2, C["z"])
            c.rect(x, y + 3, 4, 1, C["z"])

    def _with_shadow(self) -> Image.Image:
        p = self.p
        shadow = Canvas()
        w = (8.5 if p.pose != "sit" else 6.5) * max(0.45, 1.0 - p.lift / 14.0) * p.sx
        shadow.ellipse(16.0 + p.dx, 30.6, w, 1.2, C["shadow"])
        if not p.shadow:
            return self.c.img
        base = shadow.img
        base.alpha_composite(self.c.img)
        return base


def draw_bone(c: "Canvas", x: int, y: int) -> None:
    """Knochen 9 x 4 Pixel, linke obere Ecke (x, y)."""
    for dx, dy in ((0, 0), (0, 3), (8, 0), (8, 3)):
        c.rect(x + dx - 1, y + dy - 1, 3, 3, C["out"])
    c.rect(x, y, 9, 4, C["out"])
    c.rect(x + 1, y + 1, 7, 2, C["bone"])
    for dx, dy in ((0, 0), (0, 3), (8, 0), (8, 3)):
        c.put(x + dx, y + dy, C["bone"])
    c.rect(x + 2, y + 2, 5, 1, C["bone_sh"])


def draw_ball(c: "Canvas", x: int, y: int) -> None:
    """Ball, ca. 5 x 5 Pixel."""
    c.ellipse(x + 2.5, y + 2.5, 3.4, 3.4, C["out"])
    c.ellipse(x + 2.5, y + 2.5, 2.5, 2.5, C["ball"])
    c.put(x + 1, y + 1, C["ball_hi"])
    c.put(x + 2, y + 1, C["ball_hi"])


def floor_align(img: Image.Image, floor: int = FLOOR_ROW, cx: float | None = None) -> Image.Image:
    """Schiebt den Inhalt so, dass die unterste Konturzeile auf `floor` liegt (und optional die
    Mitte auf cx). Gibt ein neues Bild mit weichem Schatten zurück."""
    box = img.getbbox()
    if box is None:
        return img
    dy = floor - (box[3] - 1)
    dx = 0 if cx is None else int(round(cx - (box[0] + box[2]) / 2))
    out = Canvas()
    w = max(4.0, (box[2] - box[0]) / 2 - 1)
    out.ellipse(16.0, 30.6, w, 1.2, C["shadow"])
    out.img.alpha_composite(img, (dx, dy))
    return out.img


def rolled(p: "Pose", angle: float) -> Image.Image:
    """Liegender Hund, um seine Mitte gedreht (für die Rolle), auf den Boden gesetzt."""
    img = Dog(replace(p, shadow=False)).render()
    box = img.getbbox()
    center = ((box[0] + box[2]) / 2, (box[1] + box[3]) / 2)
    # in größere Fläche, damit beim Drehen nichts abgeschnitten wird
    big = Image.new("RGBA", (S * 2, S * 2), (0, 0, 0, 0))
    big.alpha_composite(img, (S // 2, S // 2))
    rot = big.rotate(angle, resample=Image.NEAREST, center=(center[0] + S // 2, center[1] + S // 2))
    rb = rot.getbbox()
    cut = rot.crop((rb[0], rb[1], rb[2], rb[3]))
    frame = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    frame.alpha_composite(cut, (int(round(16 - cut.width / 2)), max(0, FLOOR_ROW + 1 - cut.height)))
    return floor_align(frame, cx=16.0)


def on_back(legs: str) -> Image.Image:
    """Auf dem Rücken: stehender Hund kopfüber, Beine strampeln nach oben."""
    img = Dog(Pose(legs=legs, eyes="happy", tongue=True, ears="flop", tail=10, shadow=False, blush=2)).render()
    return floor_align(img.transpose(Image.FLIP_TOP_BOTTOM), cx=16.0)


# ---- Animationen ---------------------------------------------------------------------
# Jeder State: Liste einzigartiger Frames + Abspielfolge [(frame, ms), ...]

def anim_idle():
    base = Pose()
    f = [
        base,                                           # 0 Schwanz oben
        replace(base, tail=28),                         # 1 Schwanz unten
        replace(base, eyes="half"),                     # 2 halb zu
        replace(base, eyes="blink"),                    # 3 zu
        replace(base, tilt=13, ear_dy=0.6),             # 4 Kopf schief
        replace(base, tilt=13, ear_dy=0.6, tail=28),    # 5
        replace(base, tilt=13, ear_dy=0.6, eyes="blink"),  # 6 schief + blinzeln
    ]
    wag = [(0, 260), (1, 260)] * 4
    blink = [(2, 50), (3, 90), (2, 50)]
    tilt_wag = [(4, 280), (5, 280)] * 3
    seq = (wag + blink + wag + [(4, 120)] + tilt_wag + [(6, 110)] + tilt_wag + wag[:4] + blink)
    return f, seq


def anim_walk():
    b = Pose()
    f = [
        replace(b, legs=0, tail=55),
        replace(b, legs=1, bob=1.0, ear_dy=1.2, tail=35),
        replace(b, legs=2, tail=55),
        replace(b, legs=3, bob=1.0, ear_dy=1.2, tail=35),
        replace(b, legs=0, tail=55, eyes="blink"),
    ]
    step = [(0, 110), (1, 110), (2, 110), (3, 110)]
    return f, step * 6 + [(4, 110), (1, 110), (2, 110), (3, 110)]


def anim_happy():
    b = Pose(eyes="happy", tongue=True, blush=2)
    f = [
        replace(b, sx=1.1, sy=0.84, ear_dy=1.5, tail=60),                       # 0 Ausholen (Squash)
        replace(b, sx=0.88, sy=1.14, lift=2.5, ear_dy=2.2, legs="tuck", tail=30),  # 1 Absprung (Stretch)
        replace(b, lift=4.5, ears="up", legs="tuck", tail=65),                     # 2 Scheitelpunkt
        replace(b, sx=0.92, sy=1.08, lift=2.5, ears="up", tail=40),              # 3 Fallen
        replace(b, sx=1.1, sy=0.82, ear_dy=2.0, tail=60),                       # 4 Landung (Squash)
        replace(b, sx=0.97, sy=1.03, tail=35),                                   # 5 Nachfedern
        replace(b, tail=60),                                                     # 6 ruhig
    ]
    seq = [(0, 110), (1, 70), (2, 150), (3, 70), (4, 110), (5, 80), (6, 90)]
    return f, seq


def anim_sleep():
    b = Pose(pose="lie", eyes="closed", ears="droop", tail=-5, tail_len=5)
    f = [
        replace(b, z=0),
        replace(b, breathe=0.4, z=1),
        replace(b, breathe=0.6, z=2),
        replace(b, breathe=0.3, z=1, ear_dy=0.4),
    ]
    return f, [(0, 600), (1, 600), (2, 700), (3, 600)]


def anim_sad():
    b = Pose(eyes="sad", ears="droop", tail=-35, tail_len=4.2, head_dy=1.0, tilt=-6, blush=0)
    f = [
        b,
        replace(b, tear=1),
        replace(b, tear=2),
        replace(b, eyes="blink"),
    ]
    return f, [(0, 700), (1, 250), (2, 250), (0, 500), (3, 120), (0, 600)]


def anim_scared():
    b = Pose(eyes="wide", ears="back", tail=-70, tail_len=4, sx=0.94, sy=0.9, sweat=True, blush=0)
    f = [replace(b, dx=-0.5), replace(b, dx=0.5), replace(b, dx=-0.5, sy=0.88)]
    return f, [(0, 60), (1, 60), (2, 60), (1, 60)]


def anim_jealous():
    b = Pose(eyes="jealous", tilt=-10, blush=2, tail=15, ear_dy=0.4)
    f = [
        replace(b, anger=1),
        replace(b, anger=2),
        replace(b, anger=1, sx=1.0, sy=0.94, tail=20),    # Schnauben
    ]
    return f, [(0, 260), (1, 260), (0, 260), (2, 180), (1, 260)]


def anim_beg():
    b = Pose(pose="sit", eyes="sparkle", tongue=True, tilt=10, blush=2)
    f = [
        replace(b, tail=10),
        replace(b, paws=1.0, tail=-10, ear_dy=0.6),
        replace(b, paws=0.5, tail=10, eyes="blink"),
    ]
    return f, [(0, 180), (1, 180)] * 5 + [(2, 110), (1, 180)]


# ---- Physik-Animationen: Godot wählt den Frame passend zur Bewegung ---------------------

def anim_jump():
    """0 Ausholen, 1 Absprung, 2 Steigen, 3 Scheitel, 4 Sinken. Höhe macht die Physik."""
    b = Pose(eyes="open", tail=60)
    f = [
        replace(b, sx=1.14, sy=0.8, ear_dy=1.8, eyes="happy"),                          # 0
        replace(b, sx=0.86, sy=1.16, legs="tuck", ear_dy=2.4, tail=25, shadow=False),    # 1
        replace(b, sx=0.92, sy=1.08, legs="tuck", ears="back", tail=20, shadow=False),   # 2
        replace(b, legs="tuck", ears="up", tail=55, eyes="sparkle", shadow=False),       # 3
        replace(b, sx=0.94, sy=1.06, ears="up", tail=70, shadow=False),                  # 4
    ]
    return f, [(0, 120), (1, 80), (2, 120), (3, 160), (4, 160)]


def anim_land():
    b = Pose(tail=60)
    f = [
        replace(b, sx=1.2, sy=0.76, ear_dy=2.2, eyes="blink"),     # 0 Aufprall
        replace(b, sx=0.93, sy=1.07, ear_dy=-0.4),                 # 1 Hochfedern
        replace(b, sx=1.04, sy=0.96, ear_dy=0.8),                  # 2 Nachwippen
        b,                                                         # 3
    ]
    return f, [(0, 90), (1, 80), (2, 80), (3, 60)]


def anim_fall():
    """Fällt (Fenster weg oder fallen gelassen): erschrocken, Ohren fliegen hoch."""
    b = Pose(eyes="wide", ears="up", mouth="o", sweat=True, blush=0, tail=80,
             tail_len=4.5, shadow=False, sx=0.96, sy=1.05)
    f = [
        replace(b, legs="spread", ear_dy=-0.6),
        replace(b, legs="spread2", ear_dy=0.4, dx=0.5),
    ]
    return f, [(0, 90), (1, 90)]


def anim_held():
    """Am Nackenfell hochgehoben: zappelt mit den Beinen."""
    b = Pose(eyes="squeeze", ears="back", blush=2, shadow=False, sy=1.08, sx=0.95, tail=-40,
             tail_len=4.6, mouth="o")
    f = [
        replace(b, legs="spread", dx=-0.5, tail=-30),
        replace(b, legs="spread2", dx=0.5, tail=-55),
        replace(b, legs="spread", dx=0.5, tail=-30, eyes="wide"),
        replace(b, legs="spread2", dx=-0.5, tail=-55),
    ]
    return f, [(0, 80), (1, 80), (0, 80), (1, 80), (2, 80), (3, 80)]


def anim_dangle():
    """Sitzt auf einer Fensterkante und lässt die Beine baumeln."""
    b = Pose(pose="perch", eyes="open", tail=12, tail_len=4.6, shadow=False, tilt=6)
    f = [
        replace(b, swing=-1.0),
        replace(b, swing=0.0, breathe=0.2),
        replace(b, swing=1.0),
        replace(b, swing=0.0, breathe=0.2, eyes="blink"),
        replace(b, swing=-1.0, eyes="happy", tilt=12),
    ]
    swing = [(0, 260), (1, 200), (2, 260), (1, 200)]
    return f, swing * 3 + [(3, 120)] + swing * 2 + [(4, 400), (1, 200), (2, 260), (1, 200)]


# ---- Shortcut- und Reaktions-Animationen -------------------------------------------------

def anim_fetch():
    """Apportiert die App: trabt mit einem Mini-Fenster im Maul."""
    b = Pose(carry=True, eyes="happy", blush=2, tail=65)
    f = [
        replace(b, legs=0),
        replace(b, legs=1, bob=1.0, ear_dy=1.4, tail=40),
        replace(b, legs=2),
        replace(b, legs=3, bob=1.0, ear_dy=1.4, tail=40),
    ]
    return f, [(0, 70), (1, 70), (2, 70), (3, 70)]


def anim_bark():
    """Bellt (Screenshot): holt Luft, bellt zweimal."""
    b = Pose(ears="up", tail=60)
    f = [
        replace(b, sx=0.96, sy=1.04, eyes="open"),                                  # Luft holen
        replace(b, sx=1.06, sy=0.95, dx=0.6, mouth="bark", eyes="happy", bark=2),   # WUFF
        replace(b, mouth="bark", eyes="happy", bark=1, tail=40),
    ]
    return f, [(0, 160), (1, 140), (2, 110), (0, 120), (1, 140), (2, 110), (0, 200)]


def anim_sit():
    """Sitzt brav und wedelt (Komm her)."""
    b = Pose(pose="sit", eyes="open", tongue=True, blush=2, paws_down=True)
    f = [
        replace(b, tail=50),
        replace(b, tail=5),
        replace(b, tail=50, eyes="blink"),
        replace(b, tail=5, eyes="happy", tilt=10, ear_dy=0.6),
    ]
    wag = [(0, 140), (1, 140)] * 4
    return f, wag + [(2, 90)] + wag + [(3, 140), (0, 140), (3, 140), (1, 140)]


def anim_think():
    """Sitzt und denkt nach (Chat): Kopf schief, Ohren wackeln abwechselnd."""
    b = Pose(pose="sit", eyes="open", blush=2, paws_down=True, tail=15)
    f = [
        replace(b, tilt=10, ear_dy=0.0),
        replace(b, tilt=10, ear_dy=1.4),
        replace(b, tilt=-10, ear_dy=0.0),
        replace(b, tilt=-10, ear_dy=1.4),
        replace(b, tilt=10, ear_dy=0.7, eyes="blink"),
    ]
    wiggle = [(0, 160), (1, 160)] * 3
    return f, wiggle + [(4, 110)] + [(2, 160), (3, 160)] * 3


def anim_roll():
    """Trick: hinlegen, einmal über den Rücken rollen, strampeln, aufstehen, schütteln, stolz."""
    lie = Pose(pose="lie", eyes="happy", tail=20, tail_len=5, blush=2)
    f = [
        Pose(sx=1.08, sy=0.9, eyes="happy", tail=40),                 # 0 abducken
        lie,                                                          # 1 liegt
    ]
    f += [rolled(lie, a) for a in (45, 90, 135, 180, 225, 270, 315)]  # 2-8 Rolle (360°)
    f += [on_back("spread"), on_back("spread2")]                      # 9-10 strampeln
    f += [
        Pose(sx=1.08, sy=0.9, eyes="open", tail=30),                  # 11 aufstehen
        Pose(dx=-1, shake=2, ear_dy=1.4, eyes="closed", tail=60),     # 12 schütteln
        Pose(dx=1, shake=1, ear_dy=-0.6, eyes="closed", tail=20),     # 13
        Pose(eyes="happy", head_dy=-1.2, tilt=-8, tail=75, blush=2),  # 14 stolz
        Pose(eyes="sparkle", head_dy=-1.2, tilt=-8, tail=60, blush=2),  # 15 stolz, glänzt
    ]
    seq = [(0, 140), (1, 180)] + [(i, 85) for i in range(2, 9)] + [(1, 120)]
    seq += [(9, 150), (10, 150)] * 4
    seq += [(1, 140), (11, 140), (0, 100)]
    seq += [(12, 90), (13, 90)] * 4
    seq += [(14, 500), (15, 350), (14, 500)]
    return f, seq


def anim_eat():
    """Frisst den Knochen: Kopf runter, kaut mit Schmatz-Maul."""
    b = Pose(head_dy=3.5, tilt=18, carry="bone", eyes="happy", tail=60, blush=2)
    f = [
        replace(b, mouth=""),
        replace(b, mouth="o", ear_dy=0.6, tail=20),
        replace(b, mouth="", eyes="closed", tail=60),
    ]
    return f, [(0, 220), (1, 220)] * 3 + [(2, 260)] + [(0, 220), (1, 220)] * 3


def anim_ball():
    """Bringt den Ball und schaut auffordernd (Pausen-Erinnerung)."""
    b = Pose(pose="sit", eyes="sparkle", carry="ball", blush=2, paws_down=True, tilt=8)
    f = [replace(b, tail=55), replace(b, tail=10), replace(b, tail=55, eyes="blink"),
         replace(b, tail=10, tilt=-6, ear_dy=0.6)]
    wag = [(0, 150), (1, 150)] * 4
    return f, wag + [(2, 100)] + wag + [(3, 600)]


def anim_yawn():
    """Gähnt (morgens, abends)."""
    b = Pose(pose="sit", paws_down=True, tail=10, blush=1)
    f = [replace(b, eyes="half"), replace(b, eyes="closed", mouth="o", head_dy=-0.8, ears="back"),
         replace(b, eyes="closed", mouth="o", head_dy=-1.2, ears="back", tilt=6)]
    return f, [(0, 300), (1, 300), (2, 700), (1, 250), (0, 500)]


def anim_fly():
    """Regenbogen-Flug: ausgestreckt, Ohren flattern, Beine paddeln."""
    b = Pose(sx=1.12, sy=0.88, ears="up", eyes="happy", tongue=True, shadow=False, blush=2, tail=10)
    f = [replace(b, legs="spread", ear_dy=0.0), replace(b, legs="spread2", ear_dy=-1.0)]
    return f, [(0, 120), (1, 120)]


def anim_cower():
    """Duckt sich (Faust): flach, Ohren angelegt, zittert."""
    b = Pose(eyes="squeeze", ears="back", tail=-75, tail_len=3.6, sx=1.12, sy=0.8,
             blush=0, sweat=True)
    f = [replace(b, dx=-0.5), replace(b, dx=0.5), replace(b, dx=0.0, sy=0.78, eyes="wide")]
    return f, [(0, 70), (1, 70), (0, 70), (1, 70), (2, 240), (1, 70)]


def anim_sulk():
    """Schmollt (Daumen runter): sitzt, Nase hoch, Augen zu, schnaubt."""
    b = Pose(pose="sit", eyes="blink", ears="back", tilt=-14, head_dy=-0.5, blush=2,
             tail=-30, tail_len=4.4)
    f = [
        b,
        replace(b, puff=True),
        replace(b, eyes="half", tilt=-10),   # linst kurz, ob jemand guckt
    ]
    return f, [(0, 900), (1, 300), (0, 700), (2, 350), (0, 800), (1, 300)]


# Zeile, auf der der Hund steht bzw. sitzt (Standard FLOOR_ROW)
FLOOR = {"dangle": PERCH_ROW}

ANIMS = {
    "idle": anim_idle,
    "walk": anim_walk,
    "sleep": anim_sleep,
    "happy": anim_happy,
    "sad": anim_sad,
    "scared": anim_scared,
    "jealous": anim_jealous,
    "beg": anim_beg,
    "jump": anim_jump,
    "land": anim_land,
    "fall": anim_fall,
    "held": anim_held,
    "dangle": anim_dangle,
    "fetch": anim_fetch,
    "bark": anim_bark,
    "sit": anim_sit,
    "think": anim_think,
    "cower": anim_cower,
    "sulk": anim_sulk,
    "roll": anim_roll,
    "eat": anim_eat,
    "ball": anim_ball,
    "yawn": anim_yawn,
    "fly": anim_fly,
}


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    (ART / "preview").mkdir(exist_ok=True)
    meta: dict = {}
    rendered: dict[str, list[Image.Image]] = {}

    for state, fn in ANIMS.items():
        frames, seq = fn()
        imgs = [p if isinstance(p, Image.Image) else Dog(p).render() for p in frames]
        rendered[state] = imgs
        for i, img in enumerate(imgs):
            img.save(OUT / f"{state}_{i}.png")
        meta[state] = {"floor_row": FLOOR.get(state, FLOOR_ROW), "sequence": [[i, ms] for i, ms in seq]}

        # animiertes GIF zur Vorschau (8x, heller Hintergrund)
        gif = []
        for i, _ in seq:
            bg = Image.new("RGBA", (S, S), (214, 228, 245, 255))
            bg.alpha_composite(imgs[i])
            gif.append(bg.resize((S * 8, S * 8), Image.NEAREST).convert("P"))
        gif[0].save(ART / "preview" / f"{state}.gif", save_all=True, append_images=gif[1:],
                    duration=[ms for _, ms in seq], loop=0, disposal=2)

    # Einzelteile für Godot: Knochen (Füttern) und Ball
    for name, fn, size in (("item_bone", draw_bone, (13, 8)), ("item_ball", draw_ball, (8, 8))):
        cv = Canvas()
        fn(cv, 2 if name == "item_bone" else 1, 2 if name == "item_bone" else 1)
        box = cv.img.getbbox()
        cv.img.crop(box).save(OUT / f"{name}.png")

    (OUT / "animations.json").write_text(json.dumps(meta, indent=1) + "\n", encoding="utf-8")

    # Übersicht
    z = 8
    cols = max(len(v) for v in rendered.values())
    label_w = 90
    sheet = Image.new("RGBA", (label_w + cols * S * z, len(rendered) * S * z), (214, 228, 245, 255))
    draw = ImageDraw.Draw(sheet)
    for r, (state, imgs) in enumerate(rendered.items()):
        draw.text((8, r * S * z + 8), state, fill=(60, 40, 20, 255))
        for i, img in enumerate(imgs):
            sheet.alpha_composite(img.resize((S * z, S * z), Image.NEAREST), (label_w + i * S * z, r * S * z))
    sheet.save(ART / "preview.png")
    total = sum(len(v) for v in rendered.values())
    print(f"{total} Frames in {OUT.relative_to(ART.parent)}, Vorschau: art/preview.png, art/preview/*.gif")


if __name__ == "__main__":
    main()
