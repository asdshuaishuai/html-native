#!/usr/bin/env bash
# Build the Phase 0 spike guests (MoonBit -> wasm32-wasi command modules).
#
#   cmd/guest       exercises every hn:os Phase 0 import and presents a frame
#   cmd/bad_frame   submits invalid frames; tests host validation error codes
#   cmd/trap        deliberate trap; tests host trap reporting + exit code
#   cmd/wasi_probe  println -> wasi_snapshot_preview1.fd_write; tests WASI stdout
#
# Output: spikes/phase0/_build/wasm/release/build/cmd/<name>/<name>.wasm
set -euo pipefail
cd "$(dirname "$0")"

moon build --target wasm --release

for name in guest bad_frame trap wasi_probe; do
  p="_build/wasm/release/build/cmd/$name/$name.wasm"
  if [ -f "$p" ]; then
    size=$(stat -f%z "$p" 2>/dev/null || stat -c%s "$p")
    printf '  %-12s %6s bytes  %s\n' "$name" "$size" "$p"
  else
    echo "missing artifact: $p" >&2
    exit 1
  fi
done
