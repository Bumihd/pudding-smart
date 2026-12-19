"""Gemeinsame Konfiguration (config.json im Projektordner) für vision und dog-desktop."""

from __future__ import annotations

import json
import logging
from pathlib import Path

CONFIG_PATH = Path(__file__).resolve().parents[2] / "config.json"
SHORTCUT_ACTIONS = {"screenshot", "open_app", "come_here"}   # bekommen den kurzen Cooldown

log = logging.getLogger("config")


def load(path: Path = CONFIG_PATH) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        log.warning("%s fehlt, nutze Standardwerte", path)
    except json.JSONDecodeError as exc:
        log.error("%s ist kein gültiges JSON (%s), nutze Standardwerte", path, exc)
    return {}


def debounce_overrides(cfg: dict) -> dict[str, tuple[float, float]]:
    """Label -> (stable_s, cooldown_s) für Gesten mit Shortcut-Aktion."""
    sc = cfg.get("shortcuts", {})
    stable = float(sc.get("stable_s", 1.0))
    cooldown = float(sc.get("cooldown_s", 10.0))
    out = {}
    for label, entry in cfg.get("gestures", {}).items():
        if label.startswith("_") or not isinstance(entry, dict):
            continue
        if entry.get("action") in SHORTCUT_ACTIONS:
            out[label] = (float(entry.get("stable_s", stable)), float(entry.get("cooldown_s", cooldown)))
    return out
