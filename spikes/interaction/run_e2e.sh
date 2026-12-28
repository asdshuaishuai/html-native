#!/usr/bin/env bash
# Interaction defaults + wheel scrolling probe (ADR-002 Phase 1):
#   checkbox/radio/details defaults, Tab focus ring, Space toggle, Enter hx submit, overflow:scroll offset + clip + hit.
set -uo pipefail
cd "$(dirname "$0")/../.."
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
OUT="${INTERACTION_OUT:-/tmp/hn_interaction_e2e}"
mkdir -p "$OUT"
PASS=0; FAIL=0
check() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1"; fi
}
if [ "${1:-}" != "--no-build" ]; then
  host/build.sh >/tmp/hn_inter_build.log 2>&1 || { echo "[interaction] host build failed"; exit 1; }
  ( cd engine && moon build --target wasm --release >/tmp/hn_inter_wasm.log 2>&1 ) || { echo "[interaction] wasm build failed"; exit 1; }
fi

cat > "$OUT/all.events" <<'EOF'
move 35 172
down 35 172
up 35 172
wait 30
move 430 210
down 430 210
up 430 210
wait 30
move 60 245
down 60 245
up 60 245
wait 30
scroll 0 300 80 60
wait 50
move 120 112
down 120 112
up 120 112
wait 80
key down tab
key down tab
key down tab
key down tab
key down tab
key down tab
key down return
wait 80
close
EOF

"$HOST" --page demos/interaction.html --app-root . --wasm "$ENGINE" --events "$OUT/all.events" \
  --out "$OUT/final.png" --width 640 --height 620 --timeout-ms 15000 > "$OUT/run.log" 2>&1
grep -q "form: checkbox #cb1 checked=true" "$OUT/run.log"; C1=$?
grep -q "form: radio #r2 checked=true" "$OUT/run.log"; R1=$?
grep -q "form: details open=true" "$OUT/run.log"; D1=$?
grep -q "hx: GET sys://uptime?cb1=on&grp=on" "$OUT/run.log"; S1=$?
grep -qE "scroll: wheel dy=300" "$OUT/run.log"; SW=$?
grep -qE "focus: tab -> " "$OUT/run.log"; F1=$?
grep -qE "form: enter submit .*hx=true" "$OUT/run.log"; E1=$?

check "checkbox click toggles checked attr" "[ $C1 -eq 0 ]"
check "radio click checks selected radio in group" "[ $R1 -eq 0 ]"
check "summary click opens details (expands body)" "[ $D1 -eq 0 ]"
check "wheel scroll shifts content; scrolled button hit via inverse offset -> hx success" "[ $S1 -eq 0 ]"
check "wheel scroll event dispatched to container" "[ $SW -eq 0 ]"
check "Tab key moves focus ring" "[ $F1 -eq 0 ]"
check "Enter submits focused hx form control" "[ $E1 -eq 0 ]"
check "frame written" "[ -s '$OUT/final.png' ]"

# Regression: scroll + pointer events arriving in one batch (no wait between) must re-layout
# before hit-testing the click -- otherwise the click uses pre-scroll geometry and misses.
cat > "$OUT/burst.events" <<'BURSTEOF'
scroll 0 300 80 60
move 120 112
down 120 112
up 120 112
wait 80
close
BURSTEOF
"$HOST" --page demos/interaction.html --app-root . --wasm "$ENGINE" --events "$OUT/burst.events" \
  --out "$OUT/burst.png" --width 640 --height 620 --timeout-ms 15000 > "$OUT/burst.log" 2>&1
grep -q "hx: GET sys://uptime" "$OUT/burst.log"; B1=$?
check "same-batch scroll+click re-layouts before hit test (scrolled button hx fires)" "[ $B1 -eq 0 ]"

echo "== RESULT: $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
