#!/usr/bin/env bash
# 3D 软光栅基准：native release + wasm release（wasmtime WASI）。
# 用法：bash spikes/3d/run_bench.sh [native|wasm|all]   （默认 all）
# 依赖：moon、wasmtime（48.0.2 实测）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MODE="${1:-all}"
cd "$ROOT/engine"
mkdir -p ../spikes/3d/out
if [ "$MODE" = "native" ] || [ "$MODE" = "all" ]; then
  {
    echo "# hn engine 3D bench — native release (moon run --target native --release, MOONBIT_ALLOCATOR=system)"
    date
    uname -sm
    sysctl -n machdep.cpu.brand_string 2>/dev/null || true
    echo "cmd: cd engine && MOONBIT_ALLOCATOR=system moon run --target native --release scene/bench"
    MOONBIT_ALLOCATOR=system moon run --target native --release scene/bench
  } | tee ../spikes/3d/out/bench_native_release.txt
fi
if [ "$MODE" = "wasm" ] || [ "$MODE" = "all" ]; then
  {
    echo "# hn engine 3D bench — wasm release (wasmtime, WASI P1)"
    date
    uname -sm
    sysctl -n machdep.cpu.brand_string 2>/dev/null || true
    wasmtime --version
    echo "cmd: cd engine && moon build --target wasm --release scene/bench && wasmtime _build/wasm/release/build/scene/bench/bench.wasm"
    moon build --target wasm --release scene/bench >/dev/null
    wasmtime _build/wasm/release/build/scene/bench/bench.wasm
  } | tee ../spikes/3d/out/bench_wasm_release.txt
fi
