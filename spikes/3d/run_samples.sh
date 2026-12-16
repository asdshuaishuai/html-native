#!/usr/bin/env bash
# 生成伪 3D 样张（PPM）→ spikes/3d/out/，并转 PNG。
# 依赖：moon（0.1.20261104）、python3 + Pillow；资产 demos/pseudo3d/assets/*.ppm（缺失时自动退回程序纹理）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT/engine"
mkdir -p ../spikes/3d/out
# 本机 MoonBit 工具链 native release 缺少 mimalloc 库，用 system allocator 规避（debug 构建无需该变量）
MOONBIT_ALLOCATOR=system moon run --target native --release scene/samples
python3 ../spikes/3d/tools/ppm2png.py ../spikes/3d/out
