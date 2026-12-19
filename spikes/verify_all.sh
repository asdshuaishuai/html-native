#!/usr/bin/env bash
# Unified verification matrix for the wasm engine (M2–M4 slices).
# Usage: spikes/verify_all.sh [--no-build]
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
FAIL=0
run() { # name cmd...
  local name="$1"; shift
  if "$@" >/tmp/hn_verify_"$name".log 2>&1; then
    printf '  ok   %-22s %s\n' "$name" "$(grep -E 'RESULT|PASS|Total tests' /tmp/hn_verify_"$name".log | tail -1)"
  else
    printf '  FAIL %-22s (see /tmp/hn_verify_%s.log)\n' "$name" "$name"; FAIL=$((FAIL+1))
  fi
}
if [ "${1:-}" != "--no-build" ]; then
  echo "== build =="
  host/build.sh >/tmp/hn_verify_build.log 2>&1 || { echo "FAIL host build"; exit 1; }
  ( cd engine && moon build --target wasm --release >/tmp/hn_verify_wasm.log 2>&1 ) || { echo "FAIL wasm build"; exit 1; }
fi
echo "== engine =="
run native bash -c 'cd engine && moon test --target native'
echo "== regressions =="
run window_e2e bash spikes/window/run_e2e.sh --no-build
run hx_e2e bash spikes/hx/run_e2e.sh --no-build
run net_e2e bash spikes/net/run_e2e.sh
echo "== daemon =="
for t in run_e2e run_multi run_resident run_cli run_auth run_policy run_peer run_window run_capsule run_sign run_tls run_applet run_c99cli; do
  run "daemon_$t" python3 "spikes/daemon/$t.py"
done
echo "== wasm font =="
run font_e2e bash demos/font-wasm/run_e2e.sh
run font_gate python3 demos/font-wasm/gate.py
echo "== platform =="
run platform_stub bash spikes/platform/run_stub.sh
echo "== performance =="
run bench bash demos/bench/run_bench.sh
echo "== parity (strict; informational) =="
bash spikes/parity/run_parity.sh --compare-only >/tmp/hn_verify_parity.log 2>&1
grep -E '^\[parity\]' /tmp/hn_verify_parity.log | tail -1
echo "== RESULT: $FAIL failed suite(s)"
[ "$FAIL" = 0 ]
