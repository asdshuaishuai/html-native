#!/usr/bin/env bash
# C99 -> wasm engine switch gate (exit 0 only when all criteria pass).
# Current status: expected to FAIL on criterion 6b until Linux/Windows real backends exist.
set -uo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
FAIL=0

echo "== 1. full verification (fresh build unless SWITCH_GATE_NO_BUILD=1; must be 0 failed) =="
VERIFY_ARGS=()
[ "${SWITCH_GATE_NO_BUILD:-0}" = "1" ] && VERIFY_ARGS+=(--no-build)
if bash spikes/verify_all.sh "${VERIFY_ARGS[@]}" >/tmp/hn_switch_verify.log 2>&1; then
  echo "  ok   verify_all: 0 failed ($(tail -1 /tmp/hn_switch_verify.log))"
else
  echo "  FAIL verify_all: $(grep -E '^  FAIL' /tmp/hn_switch_verify.log | tr '\n' ' ') (see /tmp/hn_switch_verify.log)"; FAIL=1
fi

echo "== 2. C99 parity: text-aware core (exit code must be 0; no ERROR/SKIP; no core FAIL/UNSUPPORTED) =="
PARITY_REPORT=$(mktemp /tmp/hn_switch_parity_report.XXXXXX.md)
HN_PARITY_REPORT="$PARITY_REPORT" bash spikes/parity/run_parity.sh --compare-only \
  --pass-threshold 0.10 --partial-threshold 0.25 >/tmp/hn_switch_parity.log 2>&1
PARITY_RC=$?
rm -f "$PARITY_REPORT"
CORE_FAIL=$(grep -E '^\[run\] (FAIL|UNSUPPORTED|ERROR|SKIP)' /tmp/hn_switch_parity.log | grep -cE 'inline-flow|theme|message-card|agent-card|webpage|include-demo|ui-kit|showcase' || true)
ANY_ERR=$(grep -cE '^\[run\] (ERROR|SKIP)' /tmp/hn_switch_parity.log || true)
P=$(grep -c '^\[run\] PASS' /tmp/hn_switch_parity.log || true)
PA=$(grep -c '^\[run\] PARTIAL' /tmp/hn_switch_parity.log || true)
F=$(grep -c '^\[run\] FAIL' /tmp/hn_switch_parity.log || true)
echo "  text-aware (thresholds 10%/25%, Phase 1 tightening pending): PASS=$P PARTIAL=$PA FAIL=$F core_fail=$CORE_FAIL errors/skips=$ANY_ERR parity_exit=$PARITY_RC"
if [ "$PARITY_RC" -ne 0 ] || [ "$CORE_FAIL" != "0" ] || [ "$ANY_ERR" != "0" ]; then
  echo "  FAIL text-aware core parity gate"; FAIL=1
else
  echo "  ok   text-aware core parity gate (non-core image-lab FAIL/strict pixel parity tracked separately)"
fi

echo "== 3. performance: steady paint <=16.67ms & typical paint <=25ms (TYPICAL_PAINT_LIMIT_MS override) + full-pipeline P95 <=25ms (FULLFRAME_P95_LIMIT_MS override) =="
if bash demos/bench/run_typical.sh >/tmp/hn_switch_typical.log 2>&1 && bash demos/bench/run_bench.sh >/tmp/hn_switch_bench.log 2>&1; then
  echo "  ok   steady paint + typical paint budgets ($(grep -E 'typical inline-flow' /tmp/hn_switch_typical.log | tail -1); $(grep -E 'bench:' /tmp/hn_switch_bench.log | tail -1))"
else
  echo "  FAIL paint budget ($(tail -1 /tmp/hn_switch_typical.log 2>/dev/null); $(tail -1 /tmp/hn_switch_bench.log 2>/dev/null))"; FAIL=1
fi
# Full-pipeline interactive P95 is the reliable frame-latency gate (paint_ms first-frame cold layout is noisy 280-335ms).
if bash demos/bench/run_fullframe_bench.sh >/tmp/hn_switch_fullframe.log 2>&1; then
  echo "  ok   full-pipeline interactive ($(grep -E 'fullframe bench' /tmp/hn_switch_fullframe.log | tail -1))"
else
  echo "  FAIL full-pipeline interactive P95 gate ($(tail -2 /tmp/hn_switch_fullframe.log))"; FAIL=1
fi

echo "== 4. default text engine (wasm by default; builtin fonts load outside repo cwd) =="
if FONT_GATE_OUT=/tmp/hn_switch_fontgate_shots python3 demos/font-wasm/gate.py >/tmp/hn_switch_fontgate.log 2>&1; then
  OUTSIDE_OK=0
  ( cd /tmp && env -u HN_ASSET_ROOT "$ROOT/host/build/hn-host" \
      --page "$ROOT/examples/inline-flow.html" --app-root "$ROOT/examples" \
      --wasm "$ROOT/engine/_build/wasm/release/build/cmd/engine/engine.wasm" \
      --out /tmp/hn_font_cwd_check.png --width 700 --height 340 > /tmp/hn_font_cwd_check.log 2>&1 ) || OUTSIDE_OK=1
  if [ "$OUTSIDE_OK" = "0" ] && grep -q 'text: wasm fonts loaded: default-400' /tmp/hn_font_cwd_check.log; then
    echo "  ok   default text gate ($(grep -E 'RESULT' /tmp/hn_switch_fontgate.log | tail -1); cwd-independent builtin fonts ok)"
  else
    echo "  FAIL builtin fonts fail to load outside repo cwd"; FAIL=1
  fi
else
  echo "  FAIL default text gate"; FAIL=1
fi

echo "== 5. CLI / C99 binary compatibility =="
if python3 spikes/daemon/run_c99cli.py >/tmp/hn_switch_c99cli.log 2>&1; then
  echo "  ok   C99 dist/hn binary works against wasm daemon ($(grep -E 'RESULT' /tmp/hn_switch_c99cli.log | tail -1))"
else
  echo "  FAIL C99 hn binary compatibility"; FAIL=1
fi

echo "== 6. platform =="
if bash spikes/platform/run_stub.sh >/tmp/hn_switch_stub.log 2>&1; then
  echo "  ok   6a portable stub headless build/render ($(tail -1 /tmp/hn_switch_stub.log))"
else
  echo "  FAIL 6a portable stub headless build"; FAIL=1
fi
# 6b is satisfied only by real non-macOS window backends passing window e2e on real hosts
# (locally on Linux/Windows, or via explicit SSH/exec wrappers provided by CI).
LINUX_BACKEND_OK=0; WIN_BACKEND_OK=0
if [ -f host/hn_window_linux.c ] && ! grep -q 'hn_window_stub' host/hn_window_linux.c 2>/dev/null; then
  LINUX_BACKEND_OK=1
fi
if [ -f host/hn_window_win32.c ]; then WIN_BACKEND_OK=1; fi
P6B=0
if [ "$(uname -s)" = "Linux" ] && [ "$LINUX_BACKEND_OK" = "1" ]; then
  if python3 spikes/daemon/run_window.py >/tmp/hn_switch_linux_win.log 2>&1; then P6B=1; fi
elif [ "${SWITCH_GATE_LINUX_EXEC:-}" != "" ] && [ "${SWITCH_GATE_WIN_EXEC:-}" != "" ] && [ "$LINUX_BACKEND_OK" = "1" ] && [ "$WIN_BACKEND_OK" = "1" ]; then
  # Explicit remote exec wrappers run the real window e2e on Linux and Windows machines.
  if ${SWITCH_GATE_LINUX_EXEC} python3 spikes/daemon/run_window.py >/tmp/hn_switch_linux_win.log 2>&1 && \
     ${SWITCH_GATE_WIN_EXEC} python3 spikes/daemon/run_window.py >/tmp/hn_switch_win_win.log 2>&1; then
    P6B=1
  fi
fi
if [ "$P6B" = "1" ]; then
  echo "  ok   6b Linux/Windows real window backends present and run_window e2e passed"
else
  echo "  FAIL 6b Linux/Windows real window/GPU/HiDPI (linux_backend=$LINUX_BACKEND_OK win_backend=$WIN_BACKEND_OK; real window e2e not yet verified)"; FAIL=1
fi

echo "== 7. security/capability (executed tests, not doc grep) =="
SEC_FAIL=0
for t in run_auth run_policy run_peer run_capsule run_sign run_tls; do
  if python3 "spikes/daemon/$t.py" >/tmp/hn_switch_sec_$t.log 2>&1; then
    echo "  ok   $t ($(grep -E 'RESULT' /tmp/hn_switch_sec_$t.log | tail -1))"
  else
    echo "  FAIL $t (see /tmp/hn_switch_sec_$t.log)"; SEC_FAIL=1
  fi
done
if python3 spikes/security/run_sandbox_limits.py >/tmp/hn_switch_sec_sandbox.log 2>&1; then
  echo "  ok   sandbox_limits ($(grep -E 'RESULT' /tmp/hn_switch_sec_sandbox.log | tail -1))"
else
  echo "  FAIL sandbox_limits (see /tmp/hn_switch_sec_sandbox.log)"; SEC_FAIL=1
fi
[ "$SEC_FAIL" -ne 0 ] && FAIL=1

echo "== RESULT: switch gate $([ "$FAIL" = 0 ] && echo PASS || echo NOT PASSED) =="
exit "$FAIL"
