#!/usr/bin/env bash
# M2 PNG decoder verification: native fixture/assets tests + wasm-runtime tests.
#   bash spikes/png/run.sh [--release]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT/engine"
echo "== moon test --target native ./render"
moon test --target native ./render
echo "== moon test --target wasm ./render (real small PNG + fixtures on wasm runtime)"
moon test --target wasm ./render
if [[ "${1:-}" == "--release" ]]; then
  echo "== native release benchmark (requires MOONBIT_ALLOCATOR=system on this machine)"
  MOONBIT_ALLOCATOR=system moon test --target native --release ./render
fi
echo "== moon check --target wasm ./render"
moon check --target wasm ./render
