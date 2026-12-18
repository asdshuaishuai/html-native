#!/usr/bin/env bash
# M3 host/guest e2e (hn:os/system + hn:os/net); see verify.py / README.md
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ ! -f spikes/net/_build/wasm/release/build/cmd/net_guest/net_guest.wasm ]; then
  ( cd spikes/net && moon build --target wasm --release >/dev/null )
fi
exec python3 spikes/net/verify.py "$@"
