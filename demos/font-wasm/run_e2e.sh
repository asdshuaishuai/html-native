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
OUT4=demos/font-wasm/screenshots/default.png
./host/build/hn-host --page demos/font-wasm/default.html --app-root demos/font-wasm \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT4" --width 620 --height 200 > /tmp/font_wasm_default.log 2>&1
grep -q 'text: wasm fonts loaded: default-400' /tmp/font_wasm_default.log
test -s "$OUT4"
OUT5=demos/font-wasm/screenshots/stix.png
./host/build/hn-host --page demos/font-wasm/stix.html --app-root /System/Library/Fonts/Supplemental \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT5" --width 620 --height 200 > /tmp/font_wasm_stix.log 2>&1
grep -q 'text: wasm fonts loaded: STIXGeneral.otf' /tmp/font_wasm_stix.log
test -s "$OUT5"
OUT6=demos/font-wasm/screenshots/cid.png
./host/build/hn-host --page demos/font-wasm/cid.html --app-root demos/font-wasm \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT6" --width 620 --height 200 > /tmp/font_wasm_cid.log 2>&1
grep -q 'text: wasm fonts loaded: NotoSansCJKsc-sub.otf' /tmp/font_wasm_cid.log
test -s "$OUT6"
OUT7=demos/font-wasm/screenshots/stix-lig.png
./host/build/hn-host --page demos/font-wasm/stix-lig.html --app-root /System/Library/Fonts/Supplemental \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out "$OUT7" --width 620 --height 180 > /tmp/font_wasm_lig.log 2>&1
grep -q 'text: wasm fonts loaded: STIXGeneral.otf' /tmp/font_wasm_lig.log
test -s "$OUT7"
echo "PASS: wasm font path (Arial Latin + Arial Unicode CJK + fallback chain + builtin default + CFF/OTF STIX + CFF CID Noto + GSUB liga) rendered"
