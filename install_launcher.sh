#!/usr/bin/env bash
# Legt "Pudding.command" auf den Schreibtisch: Doppelklick startet LM Studio (Modell aus
# pet/data/llm.json), Kamera/Mikrofon, Fenster-Helper und den Hund. Das Terminal-Fenster
# dazu offen lassen; Rechtsklick auf den Hund → Beenden.
#
#   ./install_launcher.sh            nach ~/Desktop
#   ./install_launcher.sh <ordner>   woanders hin
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEST="${1:-$HOME/Desktop}/Pudding.command"

cat > "$DEST" <<EOF
#!/bin/bash
# Startet Pudding, den Desktop-Hund. Fenster offen lassen, Rechtsklick auf den Hund → Beenden.
cd "$ROOT" || { echo "Projektordner fehlt: $ROOT"; read -r; exit 1; }
./start.sh "\$@"
echo
echo "Pudding ist beendet. Dieses Fenster kann zu."
EOF
chmod +x "$DEST"

# Pudding als Symbol (sitzender Hund, groß und pixelig)
if [[ -x "$HOME/.local/bin/uv" ]] || command -v uv >/dev/null 2>&1; then
  UV="$(command -v uv || echo "$HOME/.local/bin/uv")"
  "$UV" run --directory "$ROOT/vision" python - "$ROOT/pet/sprites/sit_0.png" "$DEST" <<'PY' || true
import sys, AppKit
src, dest = sys.argv[1], sys.argv[2]
img = AppKit.NSImage.alloc().initWithContentsOfFile_(src)
if img is not None:
    size = AppKit.NSMakeSize(512, 512)
    big = AppKit.NSImage.alloc().initWithSize_(size)
    big.lockFocus()
    AppKit.NSGraphicsContext.currentContext().setImageInterpolation_(AppKit.NSImageInterpolationNone)
    img.drawInRect_(AppKit.NSMakeRect(0, 0, 512, 512))
    big.unlockFocus()
    AppKit.NSWorkspace.sharedWorkspace().setIcon_forFile_options_(big, dest, 0)
PY
fi
echo "Angelegt: $DEST"
