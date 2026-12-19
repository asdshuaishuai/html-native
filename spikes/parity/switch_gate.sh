#!/usr/bin/env bash
# C99 -> wasm engine switch gate (informational; exit 0 only when all criteria pass).
# Current status is expected to FAIL until parity/perf/switch items in docs/phase2-c99-switch.md are done.
set -uo pipefail
cd "$(dirname "$0")/../.."
FAIL=0
echo "== 1. full verification (must be 0 failed) =="
if bash spikes/verify_all.sh --no-build >/tmp/hn_switch_verify.log 2>&1; then
  echo "  ok   verify_all: 0 failed"
else
  echo "  FAIL verify_all"; FAIL=1
fi
echo "== 2. C99 parity strict (must be 0 FAIL / 0 UNSUPPORTED) =="
bash spikes/parity/run_parity.sh --compare-only >/tmp/hn_switch_parity.log 2>&1
P=$(grep -c '^\[run\] PASS' /tmp/hn_switch_parity.log || true)
PA=$(grep -c '^\[run\] PARTIAL' /tmp/hn_switch_parity.log || true)
F=$(grep -c '^\[run\] FAIL' /tmp/hn_switch_parity.log || true)
U=$(grep -c '^\[run\] UNSUPPORTED' /tmp/hn_switch_parity.log || true)
echo "  parity: PASS=$P PARTIAL=$PA FAIL=$F UNSUPPORTED=$U"
if [ "$F" != "0" ] || [ "$U" != "0" ]; then echo "  FAIL strict parity gate"; FAIL=1; else echo "  ok   strict parity gate"; fi
echo "== 3. cold start first frame (must be <= 16.7ms) =="
# Read latest measured value from docs; a machine-run bench is a separate step (demos/bench).
if grep -q '冷启动首帧 300ms 未达标' docs/phase2-performance.md 2>/dev/null; then
  echo "  FAIL cold start 300ms > 16.7ms (layout 218ms dominant)"; FAIL=1
else
  echo "  ok   cold start gate (doc status)"
fi
echo "== 4. default text engine (must be wasm by default) =="
if grep -q '默认仍是宿主' docs/phase2-text-stack.md 2>/dev/null; then
  echo "  FAIL default text is still host (needs bundled/default font strategy)"; FAIL=1
else
  echo "  ok   default text gate"
fi
echo "== 5. default CLI / C99 binary compatibility =="
echo "  FAIL C99 hn binary byte-compat not claimed (CLI subset only: hn_cli.py)"
FAIL=1
echo "== RESULT: switch gate $([ "$FAIL" = 0 ] && echo PASS || echo NOT PASSED) =="
exit "$FAIL"
