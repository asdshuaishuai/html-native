#!/usr/bin/env bash
# Automatic performance threshold for the 2000-card bench.
# Steady state: avg <= 16.67ms/frame (60fps gate; BENCH_STEADY_LIMIT_X100 override).
# Cold start: reported; --strict also requires paint_ms <= 16.7 (currently NOT met; 300ms).
set -uo pipefail
cd "$(dirname "$0")/../.."
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
OUT="${OUT:-/tmp/hn_bench.png}"
LOG=/tmp/hn_bench.log
STRICT=0
[ "${1:-}" = "--strict" ] && STRICT=1
"$HOST" --page demos/bench/cards2000.html --app-root demos/bench --wasm "$ENGINE" --out "$OUT" \
  --width 1280 --height 900 --timeout-ms 60000 > "$LOG" 2>&1 || { echo "bench run failed"; tail -5 "$LOG"; exit 1; }
AVG=$(grep -oE 'avg_ms_x100=[0-9]+' "$LOG" | tail -1 | cut -d= -f2)
FIRST=$(grep -oE 'paint_ms=[0-9]+' "$LOG" | tail -1 | cut -d= -f2)
if [ -z "$AVG" ] || [ -z "$FIRST" ]; then echo "bench parse failed"; tail -5 "$LOG"; exit 1; fi
STEADY_MS=$(awk -v a="$AVG" 'BEGIN{printf "%.2f", a/100.0}')
# Default gate 16.67ms/frame (60fps); slower CI runners may override via BENCH_STEADY_LIMIT_X100.
LIMIT_X100="${BENCH_STEADY_LIMIT_X100:-1667}"
LIMIT_MS=$(awk -v l="$LIMIT_X100" 'BEGIN{printf "%.2f", l/100.0}')
echo "bench: steady=${STEADY_MS}ms/frame (gate <=${LIMIT_MS}ms) cold_start=${FIRST}ms (target <=16.7ms)"
if [ "$AVG" -gt "$LIMIT_X100" ]; then echo "FAIL steady 60fps gate (${STEADY_MS}ms > ${LIMIT_MS}ms)"; exit 1; fi
echo "PASS steady 60fps gate"
if [ "$STRICT" = "1" ] && [ "$FIRST" -gt 17 ]; then echo "FAIL cold-start gate"; exit 1; fi
[ "$STRICT" = "1" ] && echo "PASS cold-start gate"
exit 0
