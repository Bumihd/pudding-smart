#!/usr/bin/env bash
# Vergleicht LLM-Modelle für Puddings Sprüche: gleiche 8 Events (mit Wiederholungen) pro Modell,
# Ausgabe als Markdown-Tabelle (Spruch + ms), gespeichert in llm-vergleich.md.
#
#   ./compare_llm.sh                                   # Standard: drei Modelle
#   ./compare_llm.sh google/gemma-4-e2b qwen/qwen3.8-27b
#
# Fehlende Modelle werden per `lms get` heruntergeladen. Jedes Modell wird vorher geladen und
# danach wieder entladen, falls es vorher nicht geladen war. Gemessen wird mit 15 s Timeout,
# damit auch langsame Modelle ihre echte Zeit zeigen; über 3 s (Pet-Timeout) wird markiert.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
MODELS=("$@")
if [[ ${#MODELS[@]} -eq 0 ]]; then
  MODELS=(google/gemma-4-e2b google/gemma-4-e4b qwen/qwen3.6-35b-a3b)
fi

LMS="$(command -v lms || echo "$HOME/.lmstudio/bin/lms")"
GODOT_BIN="${GODOT:-}"
for g in "$GODOT_BIN" "$(command -v godot || true)" /Applications/Godot.app/Contents/MacOS/Godot "$HOME/Applications/Godot.app/Contents/MacOS/Godot"; do
  if [[ -n "$g" && -x "$g" ]]; then GODOT_BIN="$g"; break; fi
done
[[ -x "$LMS" ]] || { echo "lms nicht gefunden (LM Studio installieren)." >&2; exit 1; }
[[ -x "$GODOT_BIN" ]] || { echo "Godot nicht gefunden." >&2; exit 1; }

"$LMS" server start >/dev/null 2>&1 || true
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
LOADED_BEFORE="$("$LMS" ps 2>/dev/null || true)"

for model in "${MODELS[@]}"; do
  echo "== $model"
  if ! "$LMS" ls 2>/dev/null | grep -qF "$model"; then
    echo "   lade herunter (lms get) ..."
    "$LMS" get "$model" -y
  fi
  if ! "$LMS" ps 2>/dev/null | grep -qF "$model"; then
    echo "   lade ins RAM ..."
    "$LMS" load "$model" -y >/dev/null
  fi
  DOG_LLM_MODEL="$model" DOG_LLM_TIMEOUT=15 DOG_TEST_TSV=1 DOG_TEST_WARMUP=1 \
    "$GODOT_BIN" --headless --path "$ROOT/pet" -s res://tools/test_llm.gd 2>/dev/null \
    | grep '^TSV' > "$TMP/$(echo "$model" | tr '/' '_').tsv" || true
  echo "   $(wc -l < "$TMP/$(echo "$model" | tr '/' '_').tsv" | tr -d ' ') Sprüche"
  if ! grep -qF "$model" <<< "$LOADED_BEFORE"; then
    "$LMS" unload "$model" >/dev/null 2>&1 || true
  fi
done

/usr/bin/python3 - "$TMP" "$ROOT/llm-vergleich.md" "${MODELS[@]}" <<'EOF'
import sys, statistics
tmp, out, models = sys.argv[1], sys.argv[2], sys.argv[3:]
rows = {}
for m in models:
    rows[m] = []
    try:
        for line in open(f"{tmp}/{m.replace('/', '_')}.tsv", encoding="utf-8"):
            _, key, count, ms, src, text, why = (line.rstrip("\n").split("\t") + [""] * 7)[:7]
            rows[m].append((key, int(count), int(ms), src, text, why))
    except FileNotFoundError:
        pass

def cell(r):
    key, count, ms, src, text, why = r
    flag = " ⚠️" if ms > 3000 else ""
    label = text.replace("|", "\\|") if src == "llm" else f"_({src}: {why or 'kein LLM'})_ {text}"
    return f"{label} · **{ms} ms**{flag}"

n = max((len(v) for v in rows.values()), default=0)
lines = ["| Event | " + " | ".join(f"`{m}`" for m in models) + " |",
         "|---|" + "---|" * len(models)]
for i in range(n):
    first = next(v[i] for v in rows.values() if len(v) > i)
    lines.append(f"| {first[0].split(':')[1]} ({first[1]}×) | " +
                 " | ".join(cell(rows[m][i]) if len(rows[m]) > i else "–" for m in models) + " |")
stats = []
for m in models:
    ms = [r[2] for r in rows[m] if r[3] == "llm"]
    hits = len(ms)
    stats.append(f"{hits}/{len(rows[m])} vom LLM, Median {int(statistics.median(ms)) if ms else '–'} ms" if rows[m] else "keine Daten")
lines.append("| **Gesamt** | " + " | ".join(stats) + " |")
table = "\n".join(lines)
open(out, "w", encoding="utf-8").write("# LLM-Vergleich für Pudding\n\n" + table + "\n\n⚠️ = über 3 s (im Pet greift dann der JSON-Fallback)\n")
print("\n" + table + f"\n\nGespeichert: {out}")
EOF
