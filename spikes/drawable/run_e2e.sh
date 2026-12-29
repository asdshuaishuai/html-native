#!/usr/bin/env bash
# HTML-in-Canvas 2D drawable end-to-end probe (ADR-002 Phase 1):
#   content="drawable" + drawable children + hn-draw placement + inverse-matrix hit routing + snapshot cache.
# Usage: bash spikes/drawable/run_e2e.sh [--no-build]
set -uo pipefail
cd "$(dirname "$0")/../.."
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
OUT="${DRAWABLE_OUT:-/tmp/hn_drawable_e2e}"
mkdir -p "$OUT"
PAGE="demos/html-in-canvas/demo.html"
PASS=0; FAIL=0
check() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1"; fi
}
if [ "${1:-}" != "--no-build" ]; then
  host/build.sh >/tmp/hn_drawable_build.log 2>&1 || { echo "[drawable] host build failed"; exit 1; }
  ( cd engine && moon build --target wasm --release >/tmp/hn_drawable_wasm.log 2>&1 ) || { echo "[drawable] wasm build failed"; exit 1; }
fi

echo "== 1. headless one-frame: drawable children rendered inside canvas =="
"$HOST" --page "$PAGE" --app-root . --wasm "$ENGINE" --out "$OUT/first.png" --width 720 --height 520 --timeout-ms 15000 > "$OUT/first.log" 2>&1
check "headless render ok" "[ -s '$OUT/first.png' ]"
check "two drawable subtrees placed" "grep -q 'drawable: .*placed=2' '$OUT/first.log'"

echo "== 2. interactive: inverse-matrix hit for A (outer target), scaled B (inner target), typing in input =="
cat > "$OUT/interact.events" <<'EOF'
move 172 197
down 172 197
up 172 197
wait 200
move 400 400
wait 150
move 502 264
down 502 264
up 502 264
wait 200
move 152 160
down 152 160
up 152 160
key down a
key down b
wait 200
move 400 400
wait 120
move 172 197
wait 120
move 400 400
wait 120
move 172 197
wait 120
move 400 400
wait 120
move 172 197
wait 120
close
EOF
"$HOST" --page "$PAGE" --app-root . --wasm "$ENGINE" --events "$OUT/interact.events" --out "$OUT/after.png" \
  --width 720 --height 520 --timeout-ms 15000 > "$OUT/interact.log" 2>&1
check "card A button triggers hx to element outside canvas" "grep -qE 'hx: GET sys://host.*ok=true text=\"[^\"]+\"' '$OUT/interact.log'"
check "scaled card B button hits via inverse transform and swaps inside card B" "grep -qE 'hx: GET sys://uptime.*target=[0-9]+.*text=\"[0-9]+ s' '$OUT/interact.log'"
check "input inside drawable card receives typed text (value=ab)" "grep -q 'input: value=ab$' '$OUT/interact.log'"
REUSES=$(grep -oE 'cache_reuses=[0-9]+' "$OUT/interact.log" | tail -1 | cut -d= -f2)
SAMPLES=$(grep -oE 'fullframe: samples=[0-9]+' "$OUT/interact.log" | tail -1 | cut -d= -f2)
echo "  info drawable cache: cache_reuses=${REUSES:-?} fullframe_samples=${SAMPLES:-?} (threshold 8)"
check "snapshot cache reused across static/no-op frames (cache_reuses=${REUSES:-?} >= 8)" \
  "[ -n '${REUSES:-}' ] && [ '${REUSES}' -ge 8 ]"
check "final frame differs from first frame" \
  "python3 -c \"from PIL import Image; a=Image.open('$OUT/first.png'); b=Image.open('$OUT/after.png'); assert a.size==b.size and a.tobytes()!=b.tobytes()\""

echo "== RESULT: $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
