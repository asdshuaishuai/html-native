#!/usr/bin/env bash
# 一次跑完：样张 + native/wasm 基准。
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
bash "$DIR/run_samples.sh"
bash "$DIR/run_bench.sh" all
python3 "$DIR/tools/bench_table.py" "$DIR/out"
