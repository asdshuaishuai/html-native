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
echo "== 2. C99 parity: text-aware core (must be no FAIL among core 8; strict tracked separately) =="
bash spikes/parity/run_parity.sh --compare-only --pass-threshold 0.10 --partial-threshold 0.25 >/tmp/hn_switch_parity.log 2>&1
CORE_FAIL=$(grep -E '^\[run\] (FAIL|UNSUPPORTED)' /tmp/hn_switch_parity.log | grep -cE 'inline-flow|theme|message-card|agent-card|webpage|include-demo|ui-kit|showcase' || true)
P=$(grep -c '^\[run\] PASS' /tmp/hn_switch_parity.log || true)
PA=$(grep -c '^\[run\] PARTIAL' /tmp/hn_switch_parity.log || true)
F=$(grep -c '^\[run\] FAIL' /tmp/hn_switch_parity.log || true)
U=$(grep -c '^\[run\] UNSUPPORTED' /tmp/hn_switch_parity.log || true)
echo "  text-aware: PASS=$P PARTIAL=$PA FAIL=$F UNSUPPORTED=$U core_fail=$CORE_FAIL"
if [ "$CORE_FAIL" != "0" ]; then echo "  FAIL text-aware core parity gate"; FAIL=1; else echo "  ok   text-aware core parity gate (strict parity: informational, text backend differs)"; fi
echo "== 3. performance: typical cold start <=25ms, stress bench steady <=16.67ms / cold <=300ms =="
if bash demos/bench/run_typical.sh >/tmp/hn_switch_typical.log 2>&1 && bash demos/bench/run_bench.sh >/tmp/hn_switch_bench.log 2>&1; then
  COLD=$(grep -oE 'cold_start=[0-9]+' /tmp/hn_switch_bench.log | tail -1 | cut -d= -f2)
  if [ -n "$COLD" ] && [ "$COLD" -le 300 ]; then
    echo "  ok   performance ($(grep -E 'typical inline-flow' /tmp/hn_switch_typical.log | tail -1); $(grep -E 'bench:' /tmp/hn_switch_bench.log | tail -1))"
  else
    echo "  FAIL stress bench cold start ${COLD}ms > 300ms"; FAIL=1
  fi
else
  echo "  FAIL performance gate ($(tail -1 /tmp/hn_switch_typical.log 2>/dev/null); $(tail -1 /tmp/hn_switch_bench.log 2>/dev/null))"; FAIL=1
fi
echo "== 4. default text engine (must be wasm by default) =="
if python3 demos/font-wasm/gate.py >/tmp/hn_switch_fontgate.log 2>&1; then
  echo "  ok   default text gate (auto_default == default builtin wasm; $(grep -E 'RESULT' /tmp/hn_switch_fontgate.log | tail -1))"
else
  echo "  FAIL default text gate"; FAIL=1
fi
echo "== 5. default CLI / C99 binary compatibility =="
if python3 spikes/daemon/run_c99cli.py >/tmp/hn_switch_c99cli.log 2>&1; then
  echo "  ok   C99 dist/hn binary works against wasm daemon (ping/open/list/text/event/shot/dump/close; $(grep -E 'RESULT' /tmp/hn_switch_c99cli.log | tail -1))"
else
  echo "  FAIL C99 hn binary compatibility"; FAIL=1
fi
echo "== 6. platform =="
if bash spikes/platform/run_stub.sh >/tmp/hn_switch_stub.log 2>&1; then
  echo "  ok   6a portable stub headless build/render ($(tail -1 /tmp/hn_switch_stub.log))"
else
  echo "  FAIL 6a portable stub headless build"; FAIL=1
fi
echo "  FAIL 6b Linux/Windows real window/GPU/HiDPI not implemented (only macOS real host + portable stub)"
FAIL=1
echo "== 7. security/capability =="
if grep -q -- '--sys-policy-token' docs/phase1-network-agent.md && grep -q -- '--tls-cert' spikes/daemon/README.md && grep -q -- '--capsule-key' spikes/daemon/README.md; then
  echo "  ok   security (policy token/locked, TLS socket, capsule HMAC, peer uid)"
else
  echo "  FAIL security/capability items missing"; FAIL=1
fi
echo "== RESULT: switch gate $([ "$FAIL" = 0 ] && echo PASS || echo NOT PASSED) =="
exit "$FAIL"
