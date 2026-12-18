#!/usr/bin/env bash
# spikes/parity/run_parity.sh — M2 C99 静态对等基准入口
#
# 用法:
#   spikes/parity/run_parity.sh --golden-only          # 只生成/校验 C99 golden（每例渲染两次验可复现）
#   spikes/parity/run_parity.sh                        # 默认: golden + 新引擎渲染 + 像素 diff + REPORT.md
#   spikes/parity/run_parity.sh --compare-only         # 复用 golden，只跑新引擎 + 报告（M2 迭代常用）
#   spikes/parity/run_parity.sh --only a,b             # 子集
#   spikes/parity/run_parity.sh --help                 # 完整参数（host/engine/oracle/阈值等）
#
# 本脚本是薄入口：参数解析、渲染、diff、报告均在 parity.py（PIL + numpy）。
# 退出码: 0 = 流程完成且报告已写（即使存在 PASS/PARTIAL/FAIL 差异）；
#         1 = 致命错误（oracle/manifest/golden 缺失等）；2 = 有 ERROR/SKIP（新引擎缺失/渲染失败），报告仍已写。
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PY="${PYTHON:-python3}"

if ! command -v "$PY" >/dev/null 2>&1; then
  echo "[parity] 错误: 找不到 $PY；需要 Python 3 + PIL(Pillow) + numpy 做像素 diff。" >&2
  exit 1
fi
if ! "$PY" -c 'import PIL, numpy' >/dev/null 2>&1; then
  echo "[parity] 错误: $PY 缺少 PIL(Pillow) 或 numpy；请先安装（python3 -m pip install pillow numpy）。" >&2
  exit 1
fi

export HN_PARITY_ROOT="$ROOT"
exec "$PY" "$DIR/parity.py" "$@"
