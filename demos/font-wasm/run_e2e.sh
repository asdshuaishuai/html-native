#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=demos/font-wasm/screenshots/demo.png
./host/build/hn-host --page demos/font-wasm/demo.html --app-root /System/Library/Fonts/Supplemental \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT" --width 620 --height 220 > /tmp/font_wasm_e2e.log 2>&1
grep -q 'text: wasm fonts loaded: Arial.ttf' /tmp/font_wasm_e2e.log
test -s "$OUT"
OUT2=demos/font-wasm/screenshots/cjk.png
./host/build/hn-host --page demos/font-wasm/cjk.html --app-root /System/Library/Fonts/Supplemental \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT2" --width 620 --height 220 > /tmp/font_wasm_cjk.log 2>&1
grep -q 'text: wasm fonts loaded: Arial Unicode.ttf' /tmp/font_wasm_cjk.log
test -s "$OUT2"
OUT3=demos/font-wasm/screenshots/fallback.png
./host/build/hn-host --page demos/font-wasm/fallback.html --app-root /System/Library/Fonts/Supplemental \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT3" --width 620 --height 220 > /tmp/font_wasm_fallback.log 2>&1
grep -q 'text: wasm fonts loaded: Arial.ttf' /tmp/font_wasm_fallback.log
test -s "$OUT3"
echo "PASS: wasm font path (Arial Latin + Arial Unicode CJK + fallback chain) rendered"
