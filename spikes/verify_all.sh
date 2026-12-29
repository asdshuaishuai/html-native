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
    # Surface the failing assertions right in the matrix output (also visible in CI logs).
    grep -E '^  FAIL|FAIL |RESULT: [1-9]' /tmp/hn_verify_"$name".log 2>/dev/null | head -6 | sed 's/^/       /'
  fi
}
if [ "${1:-}" != "--no-build" ]; then
  echo "== build =="
  host/build.sh >/tmp/hn_verify_build.log 2>&1 || { echo "FAIL host build"; exit 1; }
  ( cd engine && moon build --target wasm --release >/tmp/hn_verify_wasm.log 2>&1 ) || { echo "FAIL wasm build"; exit 1; }
fi
echo "== engine =="
run native bash -c 'cd engine && moon test --target native'
run abi_contract python3 spikes/abi/check_abi_contract.py
echo "== regressions =="
# window_e2e builds its own cocoa_probe (compiles hn_window_macos.c) + event_guest; must rebuild after host window-backend changes.
run window_e2e bash spikes/window/run_e2e.sh
run hx_e2e bash spikes/hx/run_e2e.sh --no-build
run default_triggers_e2e python3 spikes/hx/run_default_triggers_e2e.py
run form_scope_e2e python3 spikes/hx/run_form_scope_e2e.py
run net_e2e bash spikes/net/run_e2e.sh
run host_policy_unit bash spikes/security/run_host_policy_test.sh
run sandbox_limits python3 spikes/security/run_sandbox_limits.py
run drawable_e2e bash spikes/drawable/run_e2e.sh --no-build
run interaction_e2e bash spikes/interaction/run_e2e.sh --no-build
run cursor_e2e python3 spikes/interaction/run_cursor_e2e.py
run form_constraints_e2e python3 spikes/interaction/run_form_constraints_e2e.py
run form_reset_e2e python3 spikes/interaction/run_form_reset_e2e.py
run validation_bubble_e2e python3 spikes/interaction/run_validation_bubble_e2e.py
run select_popup_e2e python3 spikes/interaction/run_select_popup_e2e.py
run geom_pattern_e2e python3 spikes/interaction/run_geom_and_pattern_e2e.py
run popup_surface_e2e python3 spikes/interaction/run_popup_surface_e2e.py
run presence_reveal_e2e python3 spikes/interaction/run_presence_reveal_e2e.py
run disabled_e2e python3 spikes/interaction/run_disabled_e2e.py
run text_selection_e2e python3 spikes/interaction/run_text_selection_e2e.py
run input_selection_e2e python3 spikes/interaction/run_input_selection_e2e.py
run clipboard_keys_e2e python3 spikes/interaction/run_clipboard_keys_e2e.py
run ellipsis_e2e python3 spikes/interaction/run_ellipsis_e2e.py
run progress_tooltip_e2e python3 spikes/interaction/run_progress_tooltip_e2e.py
run indeterminate_progress_e2e python3 spikes/interaction/run_indeterminate_progress_e2e.py
run dialog_e2e python3 spikes/interaction/run_dialog_e2e.py
run popover_e2e python3 spikes/interaction/run_popover_e2e.py
run glass_e2e python3 spikes/interaction/run_glass_e2e.py
run ime_e2e python3 spikes/interaction/run_ime_e2e.py
run caret_e2e python3 spikes/interaction/run_caret_e2e.py
run pipe_cache_ab python3 spikes/interaction/run_pipe_cache_ab.py
run html3d_e2e bash spikes/html3d/run_e2e.sh --no-build
run html3d_multi_e2e bash spikes/html3d/run_multi_e2e.sh --no-build
echo "== a2ui =="
run a2ui_e2e python3 spikes/a2ui/run_a2ui_e2e.py
run a2ui_catalog_e2e python3 spikes/a2ui/run_a2ui_catalog_e2e.py
run a2ui_checks_e2e python3 spikes/a2ui/run_a2ui_checks_e2e.py

echo "== daemon =="
for t in run_e2e run_multi run_resident run_cli run_auth run_policy run_peer run_window run_hotupdate run_capsule run_sign run_tls run_applet run_c99cli; do
  run "daemon_$t" python3 "spikes/daemon/$t.py"
done
echo "== wasm font =="
run font_e2e env FONT_OUT_DIR=/tmp/hn_font_e2e bash demos/font-wasm/run_e2e.sh
run font_gate env FONT_GATE_OUT=/tmp/hn_font_gate python3 demos/font-wasm/gate.py
echo "== platform =="
run platform_stub bash spikes/platform/run_stub.sh
echo "== performance =="
run bench bash demos/bench/run_bench.sh
run fullframe_bench env FULLFRAME_P95_LIMIT_MS="${FULLFRAME_P95_LIMIT_MS:-25}" bash demos/bench/run_fullframe_bench.sh
run typical_bench env TYPICAL_PAINT_LIMIT_MS="${TYPICAL_PAINT_LIMIT_MS:-25}" bash demos/bench/run_typical.sh
echo "== parity (strict; informational) =="
HN_PARITY_REPORT=/tmp/hn_verify_parity_REPORT.md bash spikes/parity/run_parity.sh --compare-only >/tmp/hn_verify_parity.log 2>&1
grep -E '^\[parity\]' /tmp/hn_verify_parity.log | tail -1
echo "== release bundle =="
# Rebuild the release bundle whenever we built (it embeds host/wasm/dylib packaging). In --no-build
# mode rebuild when missing or any bundled input (host, wasm, daemon/adapter, CLI, fonts, builder)
# is newer than its copy in dist, so bundle_e2e never tests a stale bundle.
DIST_DIR=$(ls -dt dist/hn-wasm-* 2>/dev/null | head -1)
BUNDLE_STALE=0
if [ -z "$DIST_DIR" ] || [ ! -x "$DIST_DIR/bin/hn" ]; then
  BUNDLE_STALE=1
else
  for pair in \
    "engine/_build/wasm/release/build/cmd/engine/engine.wasm:$DIST_DIR/share/hn/engine.wasm" \
    "spikes/daemon/daemon.py:$DIST_DIR/libexec/hn/spikes/daemon/daemon.py" \
    "spikes/a2ui/a2ui_adapter.py:$DIST_DIR/libexec/hn/spikes/a2ui/a2ui_adapter.py" \
    "tools/hn_next.c:$DIST_DIR/bin/hn" \
    "examples/hx-test-get.html:$DIST_DIR/share/hn/examples/hx-test-get.html" \
    "examples/inline-flow.html:$DIST_DIR/share/hn/examples/inline-flow.html" \
    "demos/glass.html:$DIST_DIR/share/hn/examples/glass.html" \
    "demos/interaction.html:$DIST_DIR/share/hn/examples/interaction.html" \
    "assets/fonts/NotoSansSC-Regular.ttf:$DIST_DIR/share/hn/assets/fonts/NotoSansSC-Regular.ttf" \
    "assets/fonts/NotoSansSC-Bold.ttf:$DIST_DIR/share/hn/assets/fonts/NotoSansSC-Bold.ttf" \
    "assets/fonts/OFL.txt:$DIST_DIR/share/hn/assets/fonts/OFL.txt" \
    "scripts/build-release-bundle.sh:$DIST_DIR/bin/hn"; do
    src="${pair%%:*}"; dst="${pair#*:}"
    if [ ! -f "$dst" ] || [ "$src" -nt "$dst" ]; then BUNDLE_STALE=1; fi
  done
  # host/build.sh always recompiles hn-host (fresh mtime), so compare host *sources* to the
  # bundled binary instead of the build output.
  if [ -n "$(find host -maxdepth 1 \( -name '*.c' -o -name '*.h' -o -name 'build.sh' \) -newer "$DIST_DIR/bin/hn-host" 2>/dev/null)" ]; then
    BUNDLE_STALE=1
  fi
fi
if [ "${1:-}" != "--no-build" ] || [ "$BUNDLE_STALE" = "1" ]; then
  if bash scripts/build-release-bundle.sh >/tmp/hn_verify_bundle_build.log 2>&1; then
    echo "  rebuilt release bundle -> dist (fresh host/wasm)"
  else
    echo "FAIL release bundle build (see /tmp/hn_verify_bundle_build.log)"; exit 1
  fi
fi
run bundle_e2e env HN_BUNDLE_SKIP_BUILD=1 python3 spikes/release/run_bundle_e2e.py

echo "== RESULT: $FAIL failed suite(s)"
[ "$FAIL" = 0 ]
