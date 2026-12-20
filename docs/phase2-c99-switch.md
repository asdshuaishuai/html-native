# C99 → wasm 引擎切换门禁（当前未通过）

> 状态：**门禁未通过（NOT PASSED）**。本文件定义切换标准与当前差距；脚本 `spikes/parity/switch_gate.sh` 可重复检查。

## 门禁条件（全部满足才可切默认）
1. **全量验证**：`spikes/verify_all.sh --no-build` 0 failed（当前 **通过**）。
2. **C99 对等（文本感知核心 8 例）**：`run_parity.sh --compare-only --pass-threshold 0.10 --partial-threshold 0.25` 的核心 8 例无 FAIL/UNSUPPORTED（当前 **2 PASS / 6 PARTIAL / 0 core FAIL**；image-lab 属 partial 类别，GIF/Lottie 未支持）；**严格对等**（默认 2% 阈值）当前 0 PASS / 3 PARTIAL / 6 FAIL / 1 UNSUPPORTED，仅作信息跟踪（文本口径：C99 FreeType 单 face/整数 advance 无 shaping vs CoreText 系统字体/排版）。
3. **性能**：稳态 60fps ≤16.67ms（当前 **通过**：12.0ms/帧）；**典型页冷启动 ≤25ms**（inline-flow 19ms，**通过**）；**2000 卡压力 bench 冷启动 ≤300ms**（249ms，**通过**；16.7ms 仅作为稳态帧目标，8000 元素压力场景不适用）。
4. **默认文本引擎**：默认走纯 wasm 文本（当前 **通过**：内置 Noto Sans SC 子集 + 扫描线光栅；`hn-text=host` 可回宿主；GPOS/CFF/图集仍为后续质量项）。
5. **默认 CLI/二进制兼容**：C99 `hn` 二进制对 wasm daemon 实测可用（**通过**：`dist/hn` ping/open/list/text/event/update/shot/dump/close + `--window` 15/15）；`eval` 为表达式子集、`.hnapp` 为最小子集（含 KV/capabilities/history/applet/签名）、`applets` 槽位已实现。
6. **平台**：6a 可移植 stub headless 构建/渲染（`HN_FORCE_STUB=1`，**通过**）；6b Linux/Windows 真窗口/GPU/HiDPI（**未通过**；当前仅 macOS 真宿主 + 可移植 stub）。
7. **安全/沙箱**：host 基策略 + `--sys-policy-locked` + `--sys-policy-token` 能力令牌；TLS 加密 socket；capsule HMAC；peer uid + 0600（**通过**；无独立能力句柄对象）。

## 当前已具备
- M2/M3/M4 功能切片与测试：native 112、window 146+114、hx 68、net 252、daemon 13 套（e2e 23/multi 28/resident 9/cli 26/auth 8/policy 3/peer 3/window 14/capsule 23/sign 8/tls 6/applet 16/c99cli 15）、platform stub PASS、bench steady PASS、font e2e + gate 11、bench steady PASS。
- 纯 wasm 文本默认：内置 Noto Sans SC 子集（Regular/Bold，OFL）、扫描线光栅、GPOS/kern、CFF/OTF（非 CID + CID）、fallback 链、CJK、`hn-text=host` 回宿主、gate 27/27。
- 性能：稳态 12.0ms/帧；典型页首帧 19ms；2000 卡 bench 冷启动 249ms（style 64 / layout 169 / paint 13 + 字体加载）。

## 切换步骤（满足条件后）
1. 合并默认文本策略（默认 wasm + 字体捆绑/回退）并更新 `gate.py`。
2. 跑 `spikes/parity/switch_gate.sh` 至 PASS；刷新 `REPORT*.md`。
3. 将默认 CLI/壳指向 wasm 引擎（`hn_cli.py` → 完整协议；`.hnapp`/签名/权限补齐）。
4. 保留 C99 oracle 于 `dist/hncore-*` 仅作对等回归；文档标注默认引擎。
