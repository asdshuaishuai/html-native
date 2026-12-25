#!/usr/bin/env bash
# Multi-mesh HTML-in-Scene probe (ADR-002 Phase 2):
#   1) two independent HTML planes in one <hn-scene> each route clicks to their own hx targets;
#   2) an opaque geometry mesh in front occludes raycast clicks (no click-through to hidden HTML).
set -uo pipefail
cd "$(dirname "$0")/../.."
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
OUT="${HTML3D_OUT:-/tmp/hn_html3d_e2e}"
mkdir -p "$OUT"
PASS=0; FAIL=0
check() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1"; fi
}
if [ "${1:-}" != "--no-build" ]; then
  host/build.sh >/tmp/hn_h3d_build.log 2>&1 || { echo "[html3d] host build failed"; exit 1; }
  ( cd engine && moon build --target wasm --release >/tmp/hn_h3d_wasm.log 2>&1 ) || { echo "[html3d] wasm build failed"; exit 1; }
fi

echo "== 1. multi-mesh scene: independent routing to two HTML panels =="
"$HOST" --page demos/scene3d/multi.html --app-root . --wasm "$ENGINE" --out "$OUT/m_first.png" --width 960 --height 620 --timeout-ms 15000 > "$OUT/m_first.log" 2>&1
grep -q "multi_meshes=3" "$OUT/m_first.log"
check "scene rendered 3 meshes (sphere + 2 HTML planes)" "grep -q 'multi_meshes=3' '$OUT/m_first.log'"
QAXY=$(grep -oE 'multi3d: proj #btnA -> [0-9]+,[0-9]+' "$OUT/m_first.log" | tail -1 | sed 's/.*-> //')
QBXY=$(grep -oE 'multi3d: proj #btnB -> [0-9]+,[0-9]+' "$OUT/m_first.log" | tail -1 | sed 's/.*-> //')
check "projected centers for A and B exist" "[ -n '$QAXY' ] && [ -n '$QBXY' ]"
AX=${QAXY%,*}; AY=${QAXY#*,}; BX=${QBXY%,*}; BY=${QBXY#*,}
cat > "$OUT/m_normal.events" <<EOF
down $AX $AY
up $AX $AY
wait 80
down $BX $BY
up $BX $BY
wait 80
close
EOF
"$HOST" --page demos/scene3d/multi.html --app-root . --wasm "$ENGINE" --events "$OUT/m_normal.events" --out "$OUT/m_after.png" --width 960 --height 620 --timeout-ms 15000 > "$OUT/m_normal.log" 2>&1
check "click on panel A button hits A's hx (sys://host)" "grep -q 'hx: GET sys://host' '$OUT/m_normal.log'"
check "click on panel B button hits B's hx (sys://uptime)" "grep -q 'hx: GET sys://uptime' '$OUT/m_normal.log'"

echo "== 2. occlusion: sphere in front of panel A button blocks click-through =="
# Projected btnA coordinate from non-occluded page gives exact point now hidden behind sphere:
cat > "$OUT/m_occ.events" <<EOF
down $AX $AY
up $AX $AY
wait 80
down $BX $BY
up $BX $BY
wait 80
close
EOF
"$HOST" --page demos/scene3d/multi-occlude.html --app-root . --wasm "$ENGINE" --events "$OUT/m_occ.events" --out "$OUT/m_occ.png" --width 960 --height 620 --timeout-ms 15000 > "$OUT/m_occ.log" 2>&1
if grep -q 'hx: GET sys://host' "$OUT/m_occ.log"; then NO_HOST=1; else NO_HOST=0; fi
check "occluded panel A button is NOT clicked through sphere" "[ $NO_HOST -eq 0 ]"
check "unoccluded panel B still works in occlusion fixture" "grep -q 'hx: GET sys://uptime' '$OUT/m_occ.log'"

echo "== RESULT: $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
