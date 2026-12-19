#!/usr/bin/env bash
# Typical-page cold-start gate: first-frame paint <= 25ms (1.5 frames; stress bench has its own <=300ms budget).
set -uo pipefail
cd "$(dirname "$0")/../.."
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
LOG=/tmp/hn_typical.log
"$HOST" --page examples/inline-flow.html --app-root examples --wasm "$ENGINE" --out /tmp/hn_typical.png \
  --width 700 --height 340 --timeout-ms 15000 > "$LOG" 2>&1 || { echo "typical run failed"; tail -5 "$LOG"; exit 1; }
FIRST=$(grep -oE 'paint_ms=[0-9]+' "$LOG" | tail -1 | cut -d= -f2)
if [ -z "$FIRST" ]; then echo "typical parse failed"; tail -5 "$LOG"; exit 1; fi
echo "typical inline-flow: first paint=${FIRST}ms (gate <=25ms)"
if [ "$FIRST" -gt 25 ]; then echo "FAIL typical cold-start gate"; exit 1; fi
echo "PASS typical cold-start gate"
