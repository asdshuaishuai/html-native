# macOS 宿主适配完成说明（2026-12-30）

> 范围：MoonBit/wasm 引擎（路线 A，无页面 JS）的 **macOS 宿主适配** 与 **跨平台抽象层** 收口。
> 结论：macOS 宿主开发与适配已完成并通过全量门禁；Linux/Windows 真宿主后端按约定**不在本阶段范围**，
> 仅保留可移植 stub 供编译/无头验证（Linux CI 已实跑）。

## 1. 交付范围与结论

| 项目 | 状态 |
|---|---|
| macOS 原生窗口（Cocoa/AppKit，纯 C 经 ObjC runtime） | ✅ 完成（`host/hn_window_macos.c`） |
| macOS 文本后端（CoreText 回退；默认走 wasm 文本栈） | ✅ 完成（`host/hn_text_macos.c`） |
| macOS OS 服务（内存/电量/剪贴板/open/notify/自身路径/RSS） | ✅ 完成（`host/hn_platform_os_macos.c`） |
| 通用宿主 `hn_host.c`（wasmtime + WASI + `hn:os` ABI） | ✅ 零 `#ifdef __APPLE__`，平台差异全在三个接口头之后 |
| 可移植 stub 后端（window/text/platform_os） | ✅ 完成；Linux CI 用其构建并实跑无头套件 |
| MoonBit native 宿主（`hn-host-mb`） | ✅ macOS 构建并通过 phase0/net 回归（非 Darwin 跳过） |
| 自包含发行包 `dist/hn-wasm-darwin-arm64/` | ✅ 完成（内置 dylib `@rpath`、无 Homebrew 路径/rpath、只读可运行） |
| GitHub Actions CI（macOS 全量 + Linux stub） | ✅ 双 job 全绿（见 §4） |

**不在本阶段范围**：Linux/Windows 真窗口/GPU/HiDPI 后端（switch gate 6b，按 macOS-only 约定保留为预期 FAIL）；
GPU 命令缓冲/Metal 后端（3D 走软光栅）。

## 2. 平台抽象边界

通用宿主 `host/hn_host.c` 不直接调用任何 macOS API；平台能力收敛到三个接口头，每个都有 macOS 实现 + 可移植 stub：

| 接口头 | 内容 | macOS 实现 | 可移植实现 |
|---|---|---|---|
| `host/hn_window.h` | 窗口生命周期、事件队列（move/down/up/scroll/key/text/ime/focus）、光标、glass/presence/reveal 标志（14 个函数） | `host/hn_window_macos.c` | `host/hn_window_stub.c`（`open()` 返回 -1） |
| `host/hn_text.h` | 宿主文本整形/光栅回退（3 个函数） | `host/hn_text_macos.c`（CoreText） | `host/hn_text_stub.c`（位图回退） |
| `host/hn_platform_os.h` | 内存、电量、剪贴板、open URL、通知、自身路径、RSS（9 个函数） | `host/hn_platform_os_macos.c` | `host/hn_platform_os_stub.c`（报告不可用） |

- `host/build.sh` 按 `uname -s` 选择实现：Darwin 用 macOS 后端，其他平台用 stub；`HN_FORCE_STUB=1` 可强制 stub 路径。
- `moonbit/shim.c`、`host/hn_platform_os.h` 调用方（策略测试等）均已接入抽象；共享宿主无 macOS 专属路径/命令。
- 引擎（wasm）侧不含平台假设：仅通过 `hn:os` ABI 与 WASI 访问宿主；测试中对 macOS 系统字体的引用带非 macOS 跳过保护。

## 3. macOS 宿主能力清单

- **窗口与交互**：真 Cocoa 窗（titled/frameless/transparent/click-through/always-on-top/draggable/nonactivating NSPanel）；
  滚轮滚动、checkbox/radio/details/select 默认动作、Tab/Enter 键盘交互、Unicode 码点光标与选区编辑、
  中文 IME 组合态与候选窗锚点跟随、文本选择与 Cmd+C/X/V/A、tooltip/dialog/popover、progress/meter、ellipsis。
- **玻璃化与无感出现（`hn-glass`）**：
  - 默认以**非激活 `NSPanel`** 形态出现（不激活 App、不抢 key window/键盘焦点；日志 `visible=1 key=0 active=0`，
    前台 App 在打开前/中/后保持不变），`NSVisualEffectView` 毛玻璃 + 18px 圆角 + 半透明叠层；
  - 出现位置盖住鼠标指针时自动避开指针；`hn-activate=1/0` 可切回普通激活路径；`hn-click-through` 可穿透点击；
  - `hn-presence=ghost`（及 popup/layer 缺省）不占 Dock/Cmd+Tab（`dock_policy=1`），`hn-presence=app` / `hn-surface=window` 驻留 Dock；
  - `hn-reveal=paint|fade|none` 进场过渡（`HN_REVEAL_MS` 默认 480ms，`HN_REVEAL` 环境变量覆盖）。
- **渲染**：HTML/CSS 超集、flex/table（含 rowspan/colspan）、纯 wasm 文本栈（内置 Noto Sans SC 子集 + 扫描线光栅 +
  缺字回退宿主）、2D HTML-in-Canvas（`content="drawable"` + `hn-draw` + 逆矩阵命中 + 快照缓存）、
  3D `<hn-scene>`/`<hn-mesh>`（软光栅 + 射线求交命中）。
- **协议**：`hx-*`（默认 trigger 对齐 htmx：form=submit、input=change；form-scoped params、submitter name=value）、
  `sys://` 本地桥（manifest 白名单 + host 侧强制策略）、A2UI v0.9.1（18 组件 / 14 functions / checks / action 回传 /
  双向 dataModel 同步）、同进程真热更（`hn update`，保 pid/窗口/表单值）。
- **守护进程与 CLI**：`spikes/daemon/daemon.py`（多应用 supervisor：headless/window、a2ui、persist/restore 签名胶囊、
  applet 槽位、resident、token/peer-uid/TLS 鉴权）、`spikes/daemon/hn_cli.py`、发行包内原生 `bin/hn` CLI。
- **发行包**：`scripts/build-release-bundle.sh` → `dist/hn-wasm-darwin-arm64/`（`bin/hn`、`bin/hn-host`、
  `share/hn/engine.wasm`、内置字体、`lib/` 内置 dylib、`libexec/hn/` supervisor 与 A2UI 适配器、`share/hn/examples/` 四个示例）。
  运行期状态写入 `~/.html-native/state`（`HN_STATE_DIR` 可覆盖），安装目录只读可用。

## 4. 验证与门禁

### 4.1 本地全量验证（`bash spikes/verify_all.sh`，2026-12-30 实测）

- **0 failed suites**；含：
  - `moon test --target native` **135/135**；ABI 契约审计 **4/4**；
  - window e2e（cocoa_probe 61 项 + window 146 + phase0 114）、hx 69、net 252；
  - 交互/表单/玻璃/IME 等：drawable 7、interaction 9、cursor 7、form_constraints 8、form_reset 6、
    validation_bubble 4、select_popup 7、geom_pattern 7、popup_surface 12、presence_reveal 8、disabled 8、
    text_selection 6、input_selection 5、clipboard_keys 4、ellipsis 3、progress_tooltip 7、
    indeterminate_progress 2、dialog 5、popover 6、glass 14（桌面截图不可用时 2 项跳过）、ime 7、caret 10、pipe_cache_ab 7；
  - html3d 6 + multi 6；A2UI 18 + catalog 14 + checks 19；daemon 14 套（e2e 23、multi 28、resident 9、cli 30、
    auth 8、policy 6、peer 3、window 16、hotupdate 18、capsule 24、sign 8、tls 6、applet 16、c99cli 15）；
  - font e2e + gate 34；platform stub；性能门：bench（稳态 ≤16.67ms/帧）、fullframe P95 ≤25ms（实测 13ms）、
    typical 首帧 ≤25ms；**release bundle e2e 107 项**（含只读安装、相对 socket、大页面、app id 校验、scroll、
    数值校验/规范化、`--css`、相对资源/`--app-root`、stdin/`--id`、A2UI pretty/single/BOM、随包 glass/interaction demo、
    无 Homebrew rpath、`--help` 等）。
- `SWITCH_GATE_NO_BUILD=1 bash spikes/parity/switch_gate.sh`：除 **6b**（Linux/Windows 真后端，预期 FAIL）外全部通过；
  当前仅 `6b` 一条 FAIL（`gate exit=1 total FAIL lines=1 (6b=1)`）。

### 4.2 GitHub Actions（`.github/workflows/moonbit-engine.yml`）

- **macOS（`macos-15`，arm64）**：构建 host + wasm → `verify_all.sh` → `switch_gate.sh`（仅允许 6b 预期失败）→
  断言工作树干净 → 上传 `hn-wasm-macos-arm64` artifact。runner 较慢，三个绘制延迟门通过 env 放宽：
  `FULLFRAME_P95_LIMIT_MS=80`、`TYPICAL_PAINT_LIMIT_MS=80`、`BENCH_STEADY_LIMIT_X100=4000`（40ms/帧）；
  本地默认 25/25/16.67ms 不变。
- **Linux（`ubuntu-latest`）**：`host/build.sh` 自动选 stub 后端 → wasm 构建 → native 单测 → ABI 契约审计 →
  11 个无头套件（A2UI 51 + daemon e2e/multi/cli 79 + auth/policy/peer/sign/TLS 31 = **161 项断言**）→
  host 策略单测 + 沙箱限额（epoch 中断/内存上限/空闲预算 6/6）。
- 说明：GitHub macOS arm64 runner 容量紧张时可能 15 分钟未分配（`not acquired by Runner`），
  此时 `gh run rerun <id> --failed` 重试即可；Linux job 不受影响。

## 5. 构建与使用

```bash
# 构建 host + wasm 并全量验证（自动重建 dist 发行包）
bash spikes/verify_all.sh

# 切换门（除 6b 外应全部通过）
SWITCH_GATE_NO_BUILD=1 bash spikes/parity/switch_gate.sh

# 自包含发行包
bash scripts/build-release-bundle.sh
cd dist/hn-wasm-darwin-arm64
./bin/hn daemon start
./bin/hn open hello share/hn/examples/hx-test-get.html --w 640 --h 480
./bin/hn event hello --kind click --target go
./bin/hn text hello --element out
./bin/hn update hello share/hn/examples/inline-flow.html
./bin/hn close hello && ./bin/hn daemon stop

# 随包 demo：glass.html（--window）/ interaction.html
./bin/hn open glass share/hn/examples/glass.html --window

# 验证下载的 CI artifact / 任意 bundle（不重建）
HN_BUNDLE_DIR=/path/to/bundle python3 spikes/release/run_bundle_e2e.py
```

bundle CLI 要点：`open <id> <file> [--id ID] [--app-root DIR] [--window] [--w N] [--h N] [--css f.css]`；
从文件打开时默认以页面所在目录作为资源基准（相对 `<link>`/图片可用），`--app-root` 可覆盖；
`open -`/`update -` 从 stdin 读取；`--socket` 优先于 `HN_SOCKET`（支持相对路径）；数值参数会校验并规范化；
`event` 支持 `click/move/down/up/scroll(--dx/--dy)/input/change/text`；`a2ui <file|->` 支持数组/单对象、pretty-print 与 UTF-8 BOM。

## 6. 已知边界（诚实清单）

- **平台**：Linux/Windows 真窗口/GPU/HiDPI 后端未实现（6b 预期 FAIL；stub 仅保证抽象接口可编译/无头运行）。
- **GPU**：3D 走软光栅；GPU 命令缓冲/Metal 后端未做（ADR-002 Phase 2 中列为后续）。
- **工具链**：本机 Homebrew wasmtime 为 48.0.2（CI Linux 已用官方 48.0.11 C API）；本机升级留待网络窗口。
- **文本**：CFF CID（PingFang 等）、连字/BiDi、字形图集未做；真人切系统输入法的手感仍需实测。
- **交互细节**：select 弹层鼠标点选（键盘上下切换已支持）、textarea 多行视觉折行光标、IME 精确锚点桥接、
  3D 面板上的 IME 候选窗正矩阵跟随与纹理 dirty 子矩形上传未做。
- **协议/运行时**：`eval` 仅表达式子集（无页面 JS）；`.hnapp` 为最小子集（无完整 C99 schema/历史回放）；
  A2UI `sendDataModel` 元数据、TCP/A2A 传输网关、Modal 独立原生窗口浮层未含；透明窗 `paint` 对角画刷遮罩未移植；
  `hn-spaces` 未实现。
- **DOM**：节点真删除（arena 仍保留）未做。
- **严格对等**：C99 像素级严格对等为信息项（字体口径差异），门禁采用文本感知核心对等。

## 7. 相关文档

- 架构决策与阶段进展：[ADR-002](adr-002-html-in-canvas.md)（§3.1.1 平台抽象边界、§3.1.2 无感出现）
- 切换门禁：[phase2-c99-switch.md](phase2-c99-switch.md)
- ABI 契约：[hn-os-abi.md](hn-os-abi.md)
- 性能基准：[demos/bench/README.md](../demos/bench/README.md)、[phase2-performance.md](phase2-performance.md)
- 路线图：[roadmap.md](roadmap.md)
