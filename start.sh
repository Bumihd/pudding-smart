#!/usr/bin/env bash
# Startet Vision-Service (Python), Desktop-Helper (Fensterkanten, Python) und den Hund (Godot).
# Strg+C oder Rechtsklick auf den Hund → Beenden.
#
#   ./start.sh            Kamera + Hund
#   ./start.sh --demo     ohne Kamera: spielt alle Events im 8s-Takt durch
#   ./start.sh --no-pet   nur Vision-Service (z.B. zum Debuggen, mit --debug)
#   ./start.sh --pet      nur Hund
#   ./start.sh --test-llm 5 Beispiel-Events an das LLM schicken und die Sprüche ausgeben
#   ./start.sh --setup    einmalig: Python-Pakete und Modelle laden (einziger Schritt mit Internet)
#
# Zur Laufzeit gehen keine Daten nach außen: uv läuft offline, Modelle kommen nur aus
# vision/models/, alle Server hören nur auf 127.0.0.1 (siehe README, Abschnitt Privacy).
# Weitere Argumente gehen an den Vision-Service (z.B. --camera 1 --debug).
#
# Godot-Pfad ggf. per GODOT=/Applications/Godot.app/Contents/MacOS/Godot ./start.sh
# LLM (LM Studio) abschalten: DOG_LLM=0 ./start.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
MODE="all"
VISION_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --demo) MODE="demo" ;;
    --no-pet) MODE="vision" ;;
    --pet) MODE="pet" ;;
    --test-llm) MODE="test-llm" ;;
    --setup) MODE="setup" ;;
    *) VISION_ARGS+=("$arg") ;;
  esac
done

find_godot() {
  if [[ -n "${GODOT:-}" ]]; then echo "$GODOT"; return 0; fi
  for c in godot godot4; do
    if command -v "$c" >/dev/null 2>&1; then command -v "$c"; return 0; fi
  done
  for app in /Applications/Godot*.app "$HOME"/Applications/Godot*.app; do
    if [[ -x "$app/Contents/MacOS/Godot" ]]; then echo "$app/Contents/MacOS/Godot"; return 0; fi
  done
  return 1
}

# LM Studio: Server prüfen, notfalls per `lms server start` starten und das Modell vorladen,
# damit die erste Antwort nicht in den 3-s-Timeout läuft. Ohne LM Studio läuft alles weiter.
setup_llm() {
  if [[ "${DOG_LLM:-1}" == "0" ]]; then
    echo "[llm] abgeschaltet (DOG_LLM=0), Pudding nutzt die JSON-Sprüche."
    return 0
  fi
  local cfg="$ROOT/pet/data/llm.json" url model lms=""
  url="$(/usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["base_url"].rstrip("/"))' "$cfg" 2>/dev/null || echo "http://localhost:1234/v1")"
  model="$(/usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["model"])' "$cfg" 2>/dev/null || echo "google/gemma-4-e2b")"
  if command -v lms >/dev/null 2>&1; then lms="$(command -v lms)"
  elif [[ -x "$HOME/.lmstudio/bin/lms" ]]; then lms="$HOME/.lmstudio/bin/lms"; fi

  if ! curl -s -m 2 "$url/models" >/dev/null 2>&1; then
    if [[ -z "$lms" ]]; then
      echo "[llm] LM Studio nicht erreichbar und kein 'lms' gefunden, Pudding nutzt die JSON-Sprüche."
      return 0
    fi
    echo "[llm] LM-Studio-Server läuft nicht, starte ihn ..."
    "$lms" server start --bind 127.0.0.1 >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      curl -s -m 1 "$url/models" >/dev/null 2>&1 && break
      sleep 1
    done
    if ! curl -s -m 2 "$url/models" >/dev/null 2>&1; then
      echo "[llm] Server ließ sich nicht starten, Pudding nutzt die JSON-Sprüche."
      return 0
    fi
  fi

  if [[ -n "$lms" ]] && ! "$lms" ps 2>/dev/null | grep -qF "$model"; then
    echo "[llm] Lade Modell $model ..."
    "$lms" load "$model" -y >/dev/null 2>&1 || echo "[llm] Modell ließ sich nicht vorladen, LM Studio lädt es bei der ersten Anfrage."
  fi
  echo "[llm] Pudding spricht über $model ($url)."
}

# uv-Standalone-Installer legt uv nach ~/.local/bin (nicht immer im PATH)
if ! command -v uv >/dev/null 2>&1 && [[ -x "$HOME/.local/bin/uv" ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

if [[ "$MODE" == "setup" ]]; then
  if ! command -v uv >/dev/null 2>&1; then
    echo "uv fehlt. Installieren mit:  curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
    exit 1
  fi
  echo "[setup] Python-Pakete ..."
  uv sync --directory "$ROOT/vision"
  echo "[setup] Modelle (Gesten, YOLO26n, Whisper) ..."
  uv run --directory "$ROOT/vision" dog-setup
  echo "[setup] Sprites ..."
  [[ -f "$ROOT/pet/sprites/animations.json" ]] || uv run "$ROOT/art/generate_sprites.py"
  [[ -f "$ROOT/pet/sounds/woof_woof.wav" ]] || uv run "$ROOT/art/generate_sounds.py"
  if GODOT_BIN="$(find_godot)"; then
    "$GODOT_BIN" --headless --path "$ROOT/pet" --import >/dev/null 2>&1 || true
  fi
  echo "[setup] Fertig. Ab jetzt startet alles offline:  ./start.sh"
  exit 0
fi

# Ab hier offline: uv lädt nichts nach, Bibliotheken fragen nicht im Netz an
export UV_OFFLINE=1 YOLO_OFFLINE=1 HF_HUB_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1 DO_NOT_TRACK=1

VISION_PID=""
DESKTOP_PID=""
PET_PID=""
cleanup() {
  for pid in "$PET_PID" "$VISION_PID" "$DESKTOP_PID"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
}
trap cleanup EXIT
trap 'exit 130' INT TERM

if [[ "$MODE" != "pet" && "$MODE" != "test-llm" ]]; then
  if ! command -v uv >/dev/null 2>&1; then
    echo "uv fehlt. Installieren mit:  brew install uv" >&2
    exit 1
  fi
  if ! uv sync --directory "$ROOT/vision" --quiet 2>/dev/null; then
    echo "Python-Pakete fehlen. Einmalig mit Internet:  ./start.sh --setup" >&2
    exit 1
  fi

  if [[ "$MODE" == "demo" ]]; then
    uv run --directory "$ROOT/vision" python tools/send_event.py --demo &
  else
    # ${arr[@]+...} wegen set -u bei leerem Array (bash 3.2 auf macOS)
    uv run --directory "$ROOT/vision" dog-vision ${VISION_ARGS[@]+"${VISION_ARGS[@]}"} &
  fi
  VISION_PID=$!
fi

# Fensterkanten für den Hund (läuft in allen Modi mit Hund, auch ohne Kamera)
if [[ "$MODE" != "vision" && "$MODE" != "test-llm" ]] && command -v uv >/dev/null 2>&1; then
  [[ "$MODE" == "pet" ]] && uv sync --directory "$ROOT/vision" --quiet 2>/dev/null
  uv run --directory "$ROOT/vision" dog-desktop &
  DESKTOP_PID=$!
fi

if [[ "$MODE" == "vision" ]]; then
  wait "$VISION_PID"
  exit $?
fi

if ! GODOT_BIN="$(find_godot)"; then
  echo "Godot 4 nicht gefunden. Installieren mit:  brew install --cask godot" >&2
  echo "oder Pfad setzen:  GODOT=/pfad/zu/Godot ./start.sh" >&2
  exit 1
fi

setup_llm

if [[ "$MODE" == "test-llm" ]]; then
  "$GODOT_BIN" --headless --path "$ROOT/pet" -s res://tools/test_llm.gd 2>&1 | grep -v "^Godot Engine" || true
  exit 0
fi

if [[ ! -f "$ROOT/pet/sprites/animations.json" ]]; then
  echo "[start] Sprites fehlen, erzeuge sie (offline, Pillow aus dem uv-Cache) ..."
  uv run "$ROOT/art/generate_sprites.py" || { echo "Sprites: einmalig  ./start.sh --setup" >&2; exit 1; }
fi

if [[ ! -d "$ROOT/pet/.godot" ]]; then
  echo "[start] Godot-Projekt einmalig importieren ..."
  "$GODOT_BIN" --headless --path "$ROOT/pet" --import >/dev/null 2>&1 || true
fi

echo "[start] Hund startet. Klick = streicheln, Doppelklick = Chat, ziehen = hochheben, Rechtsklick = Menü."
# im Hintergrund + wait, damit Signale sofort den Cleanup auslösen
"$GODOT_BIN" --path "$ROOT/pet" &
PET_PID=$!
wait "$PET_PID"
