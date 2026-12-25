#!/usr/bin/env bash
# M3 host/guest e2e (hn:os/system + hn:os/net); see verify.py / README.md
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "${1:-}" != "--no-build" ]; then
  ( cd spikes/net && moon build --target wasm --release >/dev/null )
fi
export HN_GUI_DRYRUN=1
if [ "${1:-}" = "--no-build" ]; then shift; fi
exec python3 spikes/net/verify.py "$@"
