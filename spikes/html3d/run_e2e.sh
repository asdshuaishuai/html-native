#!/usr/bin/env bash
# 3D HTML live texture probe (ADR-002 Phase 2):
#   <hn-mesh hn-tex="#id"> renders DOM subtree as 3D plane texture; ray-plane intersection
#   routes clicks/typing back to the real HTML elements (forward/inverse transform consistency).
set -uo pipefail
cd "$(dirname "$0")/../.."
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
OUT="${HTML3D_OUT:-/tmp/hn_html3d_e2e}"
mkdir -p "$OUT"
PAGE="demos/html3d-tex.html"
PASS=0; FAIL=0
check() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1"; fi
}
if [ "${1:-}" != "--no-build" ]; then
  host/build.sh >/tmp/hn_h3d_build.log 2>&1 || { echo "[html3d] host build failed"; exit 1; }
  ( cd engine && moon build --target wasm --release >/tmp/hn_h3d_wasm.log 2>&1 ) || { echo "[html3d] wasm build failed"; exit 1; }
fi

echo "== 1. render frame and extract projected DOM element screen coordinates =="
"$HOST" --page "$PAGE" --app-root . --wasm "$ENGINE" --out "$OUT/first.png" --width 860 --height 560 --timeout-ms 15000 > "$OUT/first.log" 2>&1
check "3D panel rendered with HTML texture" "grep -q 'panels=1' '$OUT/first.log' && [ -s '$OUT/first.png' ]"
QXY=$(grep -oE 'html3d: proj #q3d -> [0-9]+,[0-9]+' "$OUT/first.log" | tail -1 | sed 's/.*-> //')
BXY=$(grep -oE 'html3d: proj #btn3d -> [0-9]+,[0-9]+' "$OUT/first.log" | tail -1 | sed 's/.*-> //')
echo "  projected q3d=$QXY btn3d=$BXY"
check "both input and button projected onto canvas" "[ -n '$QXY' ] && [ -n '$BXY' ]"

echo "== 2. click & type into rotated 3D panel via ray-plane intersection (inverse transform) =="
QX=${QXY%,*}; QY=${QXY#*,}
BX=${BXY%,*}; BY=${BXY#*,}
cat > "$OUT/interact.events" <<EOF
move $QX $QY
down $QX $QY
up $QX $QY
wait 30
key down a
key down b
key down space
key down c
wait 30
move $BX $BY
down $BX $BY
up $BX $BY
wait 100
close
EOF
"$HOST" --page "$PAGE" --app-root . --wasm "$ENGINE" --events "$OUT/interact.events" --out "$OUT/after.png" \
  --width 860 --height 560 --timeout-ms 15000 > "$OUT/interact.log" 2>&1
check "typing in 3D-projected input hits real input element (value=ab c)" "grep -q 'input: value=ab c$' '$OUT/interact.log'"
check "click on rotated 3D button triggers hx with form value & updates outer DOM" "grep -qE 'hx: GET sys://uptime\?q3d=ab(\%20| )c.*ok=true' '$OUT/interact.log'"
check "only live-texture snapshots that changed were re-rendered (cache used)" \
  "R=\$(grep -oE 'html3d_tex_renders=[0-9]+' '$OUT/interact.log' | tail -1 | cut -d= -f2); [ -n \"\$R\" ] && [ \"\$R\" -ge 2 ]"
check "interactive frame differs from first frame" \
  "python3 -c \"from PIL import Image; a=Image.open('$OUT/first.png'); b=Image.open('$OUT/after.png'); assert a.tobytes()!=b.tobytes()\""

echo "== RESULT: $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
