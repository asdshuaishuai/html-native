#!/usr/bin/env bash
# Portable headless host path validation: build with stub window/text (HN_FORCE_STUB=1) and render.
# Linux/Windows real window/GPU/HiDPI are still not implemented; this validates the portable C path.
set -uo pipefail
cd "$(dirname "$0")/../.."
HN_FORCE_STUB=1 HN_HOST_OUT=build/hn-host-stub host/build.sh --no-mb >/tmp/hn_stub_build.log 2>&1 || { echo "stub build failed"; tail -5 /tmp/hn_stub_build.log; exit 1; }
host/build/hn-host-stub --page examples/inline-flow.html --app-root examples \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out /tmp/hn_stub.png --width 700 --height 340 --timeout-ms 15000 >/tmp/hn_stub_run.log 2>&1 || { echo "stub run failed"; tail -5 /tmp/hn_stub_run.log; exit 1; }
test -s /tmp/hn_stub.png || { echo "stub png missing"; exit 1; }
grep -q 'engine: elements=' /tmp/hn_stub_run.log || { echo "stub engine log missing"; exit 1; }
echo "PASS portable stub host (build + headless render)"
