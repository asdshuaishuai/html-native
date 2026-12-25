#!/usr/bin/env bash
# True full-pipeline interactive benchmark (style + layout + paint + present).
# Unlike legacy run_bench.sh (which times only paint_document on precomputed layout),
# this script drives real synthetic events through main.mbt's interactive loop and
# gates on the engine's reported `fullframe: p95_ms` (default budget <=25ms) (style+layout+paint+present).
set -uo pipefail
cd "$(dirname "$0")/../.."
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
OUT="${OUT:-/tmp/hn_fullframe_bench.png}"
TMPD=$(mktemp -d /tmp/hn_ffbench.XXXXXX)
trap 'rm -rf "$TMPD"' EXIT

# Generate 24 interactive mouse-move frames on a 2000-card document:
# first move within card 1 (sub-element to sub-element of same card), then across cards.
python3 - "$TMPD/moves.events" <<'EOF'
import sys
lines = []
for i in range(24):
    lines.append(f"move {40 + (i * 3) % 120} {60 + (i * 2) % 80}")
    lines.append("wait 5")
for i in range(6):
    lines.append(f"move {150 + i * 180} {80 + (i % 3) * 60}")
    lines.append("wait 5")
lines.append("close")
open(sys.argv[1], "w").write("\n".join(lines) + "\n")
EOF

"$HOST" --page demos/bench/cards2000.html --app-root demos/bench --wasm "$ENGINE" \
  --events "$TMPD/moves.events" --out "$OUT" --width 1280 --height 900 --timeout-ms 60000 > "$TMPD/run.log" 2>&1 \
  || { echo "FAIL fullframe bench host run"; tail -10 "$TMPD/run.log"; exit 1; }

LINE=$(grep -E '^.*fullframe: samples=' "$TMPD/run.log" | tail -1)
echo "fullframe bench (2000 cards, style+layout+paint+present): $LINE"
P95=$(echo "$LINE" | sed -n 's/.*p95_ms=\([0-9][0-9]*\).*/\1/p')
REUSES=$(echo "$LINE" | sed -n 's/.*layout_reuses=\([0-9][0-9]*\).*/\1/p')
if [ -z "$P95" ]; then echo "FAIL could not parse p95_ms"; exit 1; fi
# Budget: realistic event-loop full-frame P95 on 2000 cards with style/layout caching must be <= 40ms
# (legacy uncached interactive loop measured ~253ms full-frame; paint-only was ~12ms but omitted style 70ms + layout 170ms).
LIMIT="${FULLFRAME_P95_LIMIT_MS:-25}"
if [ "$P95" -gt "$LIMIT" ]; then
  echo "FAIL fullframe p95_ms=${P95}ms > ${LIMIT}ms"; exit 1
fi
echo "PASS fullframe p95 gate (p95=${P95}ms <= ${LIMIT}ms, layout_reuses=${REUSES:-0})"
