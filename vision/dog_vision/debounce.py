"""Entprellung: ein Label wird erst nach stabiler Sichtbarkeit zum Event.

Regeln pro Label:
  * muss mindestens `stable_s` Sekunden ununterbrochen gesehen werden
    (kurze Aussetzer bis `gap_s` werden toleriert, z.B. ein verpasster Frame),
  * danach `cooldown_s` Sekunden Ruhe fuer dieses Label,
  * und es feuert erst wieder, nachdem es zwischendurch verschwunden war
    (sonst wuerde eine dauerhaft sichtbare Tasse/Person jede Minute feuern).
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass
class _Track:
    first_seen: float
    last_seen: float
    armed: bool = True


class Debouncer:
    def __init__(self, stable_s: float = 1.0, cooldown_s: float = 60.0, gap_s: float = 0.6,
                 overrides: dict[str, tuple[float, float]] | None = None):
        self.stable_s = stable_s
        self.cooldown_s = cooldown_s
        self.gap_s = gap_s
        self.overrides = overrides or {}   # Label -> (stable_s, cooldown_s), z.B. App-Gesten
        self._tracks: dict[str, _Track] = {}
        self._last_fired: dict[str, float] = {}

    def status(self, now: float) -> dict[str, dict]:
        """Für die Diagnose: wie weit ist jedes sichtbare Label bis zum Event?"""
        out = {}
        for label, track in self._tracks.items():
            stable_s, cooldown_s = self.overrides.get(label, (self.stable_s, self.cooldown_s))
            left = cooldown_s - (now - self._last_fired.get(label, -1e9))
            out[label] = {"held": round(now - track.first_seen, 2), "need": stable_s,
                          "cooldown": round(max(0.0, left), 1), "armed": track.armed}
        return out

    def update(self, labels: set[str], now: float) -> list[str]:
        """Aktuelle Labels eines Frames einspeisen, liefert die zu feuernden Labels."""
        fired: list[str] = []

        for label in labels:
            track = self._tracks.get(label)
            if track is None or now - track.last_seen > self.gap_s:
                # neu aufgetaucht (oder nach Abwesenheit wieder da) -> neu scharf schalten
                track = _Track(first_seen=now, last_seen=now)
                self._tracks[label] = track
            track.last_seen = now

            stable_s, cooldown_s = self.overrides.get(label, (self.stable_s, self.cooldown_s))
            stable = now - track.first_seen >= stable_s
            cooled = now - self._last_fired.get(label, -1e9) >= cooldown_s
            if track.armed and stable and cooled:
                fired.append(label)
                track.armed = False
                self._last_fired[label] = now

        # Tracks verwerfen, die laenger weg sind
        for label in [l for l, t in self._tracks.items() if now - t.last_seen > self.gap_s]:
            del self._tracks[label]

        return fired
