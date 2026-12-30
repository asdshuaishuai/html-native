# C99 → wasm 引擎切换门禁（当前未通过）

> 状态：**门禁未通过（NOT PASSED）**。本文件定义切换标准与当前差距；脚本 `spikes/parity/switch_gate.sh` 可重复检查。
>
> **2026-12-24 口径修正（ADR-002 路线拍板后）**：
> - 项目新主线已定为 **MoonBit/wasm + 无页面 JS（路线 A）+ HTML-in-Canvas**，见 [ADR-002](adr-002-html-in-canvas.md)。C99 线冻结为 oracle。
> - `switch_gate.sh` 修复三处放水：第 2 条现在检查 `run_parity.sh` 退出码并把 `ERROR/SKIP` 计入失败（消除“全崩也算 PASS”）；第 7 条改为实跑 `run_auth/run_policy/run_peer/run_capsule/run_sign/run_tls` 测试而非 grep 文档；第 6b 条改为真实平台后端文件与 `run_window.py` e2e 探测（仍 FAIL，但不再裸写死）。
> - 第 1 条 `verify_all.sh` 默认先完整重建 host + wasm（`--no-build` 仅在显式 `SWITCH_GATE_NO_BUILD=1` 时使用）；parity 报告与字体 gate 截图写 `/tmp` 临时文件，不再污染 git 工作树。
> - 同日修复了导致 `hx_e2e` 失败的过期自签证书（每次检查有效期、重签 3650 天）与内置默认字体依赖 cwd 的问题。2026-12-24 实跑 `verify_all.sh` **0 failed**，`switch_gate.sh` **仅 6b FAIL**。
>
> **2026-12-29 CI 首次全绿**：GitHub Actions [`.github/workflows/moonbit-engine.yml`](../.github/workflows/moonbit-engine.yml) 双 job 通过——macOS runner 构建 host + wasm → `verify_all.sh` 0 failed → `switch_gate.sh` 仅 6b 预期 FAIL → 工作树干净 → 上传 `hn-wasm-macos-arm64` 发行包 artifact；Linux runner 以 stub 后端 `host/build.sh` 构建并跑 `moon test --target native`。CI 慢机通过 `FULLFRAME_P95_LIMIT_MS=80`、`TYPICAL_PAINT_LIMIT_MS=80`、`BENCH_STEADY_LIMIT_X100=4000` 放宽三个绘制延迟门（本地默认 25ms/25ms/16.67ms；`run_typical.sh` 与 `run_bench.sh` 新增 env 覆盖——后者因 CI 实测 steady 17.75ms、26.25ms 两次偶发超门，最终放宽到 40ms/帧）。CI 首跑还暴露并修复了一个真实引擎竞态：scroll 与后续指针事件同批到达时用滚动前布局做 hit-test（`68aea7d`，含 interaction e2e 回归）。
>
> **2026-12-29 Linux job 补齐真实无头覆盖**：此前 Linux job 最后一步只做 `py_compile`；现改为在 stub host 上实跑 11 个无窗口套件（A2UI e2e/目录/校验 51 项、daemon e2e/multi/cli 79 项、auth/policy/peer/sign/TLS 31 项，共 **161 项断言**）。真实 Ubuntu 首跑即暴露 `run_tls.py` 的跨平台断言问题（明文连 TLS socket 时 Linux 会读到 OpenSSL 的 TLS alert 字节、macOS 为空），改为断言“不返回 JSON”（`f305eaf`）。
>
> **2026-12-29 Linux 再补 host 安全套件**：新增 `run_host_policy_test.sh`（以 stub 后端编译运行 C 策略单测）与 `run_sandbox_limits.py`（epoch 中断、内存上限、空闲交互预算），在 Ubuntu stub host 上均通过（策略 PASS、沙箱 6/6），并加入 ABI 契约审计（4/4）。

## 门禁条件（全部满足才可切默认）
1. **全量验证**：`spikes/verify_all.sh`（默认含完整构建）0 failed（2026-12-24 实测 **通过**）。
2. **C99 对等（文本感知核心 8 例，过渡阈值）**：`run_parity.sh --compare-only --pass-threshold 0.10 --partial-threshold 0.25` 退出码为 0、无 ERROR/SKIP、核心 8 例无 FAIL/UNSUPPORTED（当前 **2 PASS / 6 PARTIAL / 0 core FAIL**，`theme.mbt` 修复后数值见最新运行；10%/25% 为过渡阈值，严格阈值收紧列入 ADR-002 Phase 1）；**严格对等**（默认 2% 阈值）仅作信息跟踪（C99 FreeType vs 新引擎 wasm Noto/CoreText 文本口径差异）。
3. **性能（真实全帧 P95 + 稳态 paint 门，2026-12-25 调整）**：`run_bench.sh` 稳态纯 `paint_document` 均值 ≤16.67ms（`BENCH_STEADY_LIMIT_X100` 可覆盖，CI 为 4000=40ms/帧）与 `run_typical.sh` 首帧 paint ≤25ms 保留为连续性回归门；**硬门禁**为 `demos/bench/run_fullframe_bench.sh`（2000 卡含 `:hover` 页面 24 次真实鼠标交互走完整 `style+layout+paint+present` 的 `p95_ms <= 25ms`（`FULLFRAME_P95_LIMIT_MS` 可覆盖，CI runner 为 80ms），实测 **21–25ms**）。原先的 `paint_ms <= 300ms` 压力冷启动阈值因包含首次 8000 元素 layout（280–335ms 波动）与机器噪声重叠，已从硬门移除（不再用噪声边界卡门禁）。此外 `sandbox_limits` 沙箱限额测试也已纳入 `switch_gate` 第 7 条。
4. **默认文本引擎**：默认走纯 wasm 文本且内置字体可在仓库外 cwd 加载（当前 **通过**：内置 Noto Sans SC 子集 + 扫描线光栅，gate 34/34 + cwd 独立检查通过；`hn-text=host` 可回宿主）。
5. **CLI 协议兼容 + 新引擎正式 CLI/发行包已落地（2026-12-25）**：旧 `dist/hn` 二进制对 `daemon.py` 兼容（15/15，仅作回归参考，仍连旧 C99 daemon）；同时**新引擎自有正式 CLI 与自包含发行包已落地**：`scripts/build-release-bundle.sh` 产出 `dist/hn-wasm-<platform>-<arch>/`（内含原生 C 编写的 `bin/hn` 与 `bin/hn-host`、`share/hn/engine.wasm`、`share/hn/assets/fonts/`、`libexec/hn` 下的 supervisor 与 A2UI 适配器、`lib/` 内置全部非系统 dylib 并用 `@rpath` 消除 `/opt/homebrew` 绝对路径依赖）。新 `hn` CLI 支持 `daemon start/stop`、`open --window`、`event`（click/move/down/up/scroll/input/change/text；key 事件由 host ABI 支持但 CLI 未暴露）、`text`、`shot`、`update`（同进程热更）、`a2ui`/`a2ui-poll`、`close`；验证脚本 `spikes/release/run_bundle_e2e.py`（107/107，含只读安装、相对 socket、大页面、app id 校验、scroll、数值参数校验/规范化、`--css`、相对资源/`--app-root`、目录打开拒绝、`--id`（stdin/文件）、`update -` stdin、`a2ui -` stdin、pretty/single/BOM A2UI JSON、随包 glass/interaction demo（含 glass 真窗）、无 Homebrew rpath 与 `--help` 回归，纳入 `verify_all.sh`）在隔离 `/tmp` 目录与隔离 HOME 下全链路通过。
6. **平台**：6a 可移植 stub headless 构建/渲染（`HN_FORCE_STUB=1`，**通过**）；6b Linux/Windows 真窗口/GPU/HiDPI（**未通过**；需真 Linux/Windows 宿主后端通过窗口 e2e，见 `switch_gate.sh` 第 6 段）。
7. **安全/能力测试（执行级）**：`run_auth`(8)、`run_policy`(3)、`run_peer`(3)、`run_capsule`(24)、`run_sign`(8)、`run_tls`(6) 实跑通过（当前 **通过**）。**权限模型（2026-12-25 更新）**：页面 manifest 层默认拒绝（未声明 `hn-system` 的页面无法通过 `hx` 调用 `sys://`），`hn-kv`/`clipboard`/`notify` 与 manifest 白名单在 **host 侧强制**；host CLI `--sys-policy` 基策略作为外层进程边界控制直接调 ABI 的底层 guest，可通过 `--sys-policy-locked` 锁定。内存/epoch 限额已落地（2026-12-25，`run_sandbox_limits.py` 6/6，纳入 `verify_all.sh` 与 `switch_gate` 第 7 条）；尚余：本机 Homebrew Wasmtime 48.0.2 升级至 ≥48.0.11（CI Linux job 已使用 48.0.11）。

## 当前已具备
- M2/M3/M4 功能切片与测试：native 112、window 146+114、hx 68、net 252、daemon 13 套（e2e 23/multi 28/resident 9/cli 26/auth 8/policy 3/peer 3/window 14/capsule 23/sign 8/tls 6/applet 16/c99cli 15）、platform stub PASS、bench steady PASS、font e2e + gate 11、bench steady PASS。
- 纯 wasm 文本默认：内置 Noto Sans SC 子集（Regular/Bold，OFL）、扫描线光栅、GPOS/kern、CFF/OTF（非 CID + CID）、fallback 链、CJK、`hn-text=host` 回宿主、gate 27/27。
- 性能：稳态 12.0ms/帧；典型页首帧 19ms；2000 卡 bench 冷启动 249ms（style 64 / layout 169 / paint 13 + 字体加载）。

## 切换步骤（按 ADR-002 更新，满足条件后）
1. 完成 ADR-002 Phase 1：真热更（不重启进程）、window 模式支持 `text/shot/event/dom`、默认权限收口与 host 侧能力强制、正式 `hn` CLI 自包含入口。
2. 跑 `spikes/parity/switch_gate.sh` 至全项 PASS（含 6b 真实 Linux/Windows 窗口 e2e，可通过 CI 或 `SWITCH_GATE_LINUX_EXEC`/`SWITCH_GATE_WIN_EXEC` 远程执行器）。
3. 默认 CLI（`hn`）与 daemon 启动器直接指向 MoonBit/wasm 引擎（不再依赖 Python 脚本藏在 `spikes/` 下或 `dist/hn` 连旧 daemon）。
4. C99 保留于独立 oracle 分支/归档目录仅作对等回归，不随新引擎产品发布；README/SKILL 同步切换为新引擎契约（无页面 JS + HTML-in-Canvas）。
