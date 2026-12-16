#!/usr/bin/env bash
# Benchmarks for the Phase 0 host spike (cold process / RSS / frame transfer).
# Builds host + guests if missing, then runs bench.py.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"

if [ ! -x "$ROOT/host/build/hn-host" ] || [ ! -x "$ROOT/host/build/hn-host-mb" ]; then
  "$ROOT/host/build.sh"
fi
if [ ! -f "$ROOT/spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm" ]; then
  "$ROOT/spikes/phase0/build.sh"
fi

python3 "$ROOT/spikes/phase0/bench.py"
