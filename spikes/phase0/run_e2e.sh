#!/usr/bin/env bash
# Phase 0 host spike — build + end-to-end acceptance.
#
#   spikes/phase0/run_e2e.sh [--no-build]
#
# Builds host/ (C host + MoonBit native host) and spikes/phase0/ guests, then
# runs verify_e2e.py (PNG pixel checks, fnv byte-transfer checks, ABI call
# evidence, traversal/symlink denial, trap/validation/usage error paths, and
# the engine placeholder if engine/_build/wasm/release/build/cmd/engine/engine.wasm
# exists).
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"

NO_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --no-build) NO_BUILD=1 ;;
    -h|--help)
      sed -n '2,11p' "$0"
      exit 0
      ;;
    *) echo "unknown arg: $arg" >&2; exit 2 ;;
  esac
done

if [ "$NO_BUILD" = 0 ]; then
  echo "== build: host/ (C host + MoonBit native host)"
  "$ROOT/host/build.sh"
  echo "== build: spikes/phase0 guests (MoonBit wasm)"
  "$ROOT/spikes/phase0/build.sh"
fi

python3 "$ROOT/spikes/phase0/verify_e2e.py" "$@"
