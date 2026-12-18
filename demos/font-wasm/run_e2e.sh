#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=demos/font-wasm/screenshots/demo.png
./host/build/hn-host --page demos/font-wasm/demo.html --app-root /System/Library/Fonts/Supplemental \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT" --width 620 --height 220 > /tmp/font_wasm_e2e.log 2>&1
grep -q 'text: wasm font loaded: Arial.ttf' /tmp/font_wasm_e2e.log
test -s "$OUT"
echo "PASS: wasm font path (Arial) rendered -> $OUT"
