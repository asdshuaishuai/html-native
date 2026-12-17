#!/usr/bin/env bash
# M1 host-side end-to-end acceptance.
#
#   spikes/window/run_e2e.sh [--no-build] [--no-phase0]
#
# Default:
#   1. build host/ (host/build.sh: C host + MoonBit native host + window backend)
#   2. build spikes/window/cmd/event_guest (MoonBit wasm) + cocoa_probe (macOS)
#   3. python3 spikes/window/verify_e2e.py
#        - cocoa_probe: window backend pixels/input/close paths (in-process)
#        - headless: old one-shot, --events (move/down/up/scroll/key/wait/close),
#          --frames limit, relative timing, exhaustion, --out last frame, CLI errors
#        - --window --events smoke (titled + transparent/frameless + timeout exit);
#          SKIPs with a note when no Aqua/WindowServer GUI session is available
#   4. old regression: spikes/phase0/run_e2e.sh --no-build (old guest/ABI)
#
# --no-build   reuse existing binaries (host, event_guest.wasm, cocoa_probe)
# --no-phase0  skip the Phase 0 e2e regression
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"

NO_BUILD=0
NO_PHASE0=0
for arg in "$@"; do
  case "$arg" in
    --no-build) NO_BUILD=1 ;;
    --no-phase0) NO_PHASE0=1 ;;
    -h|--help)
      sed -n '2,21p' "$0"
      exit 0
      ;;
    *) echo "unknown arg: $arg" >&2; exit 2 ;;
  esac
done

if [ "$NO_BUILD" = 0 ]; then
  echo "== build: host/ (C host + MoonBit native host + window backend)"
  "$ROOT/host/build.sh"
  echo "== build: spikes/window/cmd/event_guest (MoonBit wasm)"
  ( cd spikes/window && moon build --target wasm --release >/dev/null )
  WASM="spikes/window/_build/wasm/release/build/cmd/event_guest/event_guest.wasm"
  if [ -f "$WASM" ]; then
    printf '  %-18s %6s bytes  %s\n' "event_guest" "$(stat -f%z "$WASM" 2>/dev/null || stat -c%s "$WASM")" "$WASM"
  else
    echo "missing artifact: $WASM" >&2
    exit 1
  fi
  if [ "$(uname -s)" = "Darwin" ]; then
    echo "== build: spikes/window/_build/cocoa_probe (macOS window backend probe)"
    mkdir -p spikes/window/_build
    cc -O2 -Wall -Wextra spikes/window/cocoa_probe.c \
      -framework Cocoa -framework QuartzCore -framework CoreGraphics \
      -o spikes/window/_build/cocoa_probe
  fi
fi

echo
echo "== verify: spikes/window/verify_e2e.py"
python3 spikes/window/verify_e2e.py

if [ "$NO_PHASE0" = 0 ]; then
  echo
  echo "== regression: spikes/phase0/run_e2e.sh --no-build (old guest/ABI must stay green)"
  if [ ! -f spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm ]; then
    echo "[window-e2e] phase0 guests missing; building spikes/phase0"
    spikes/phase0/build.sh
  fi
  if [ ! -x host/build/hn-host ] || [ ! -x host/build/hn-host-mb ]; then
    echo "[window-e2e] host binaries missing; running host/build.sh"
    host/build.sh
  fi
  bash spikes/phase0/run_e2e.sh --no-build
fi
