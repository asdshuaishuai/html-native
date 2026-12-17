# Phase 0 可行性报告：MoonBit + wasm/WASI 引擎基座（go）

> 日期：2026-12-17 · 分支：`feat/moonbit-wasm-engine` · 方案：`docs/migration-moonbit-wasi.md`（v0.5）
> 结论：**go**。v0.5 的最关键假设——"MoonBit 编译 wasm 引擎 + WASI P1 + `hn:os` 自定义导入 + Wasmtime 薄宿主（含 MoonBit native 宿主）"——已端到端跑通；HTML/CSS 解析引擎与伪 3D 渲染基线已接入并出图/出基准。未验证项是窗口/输入/网络/纯 wasm 文本栈（按 Phase 2+ 计划）。

## 1. 已验证的基座事实

| # | 假设 | 结果 | 证据 |
|---|---|---|---|
| 1 | MoonBit `--target wasm` 产出可被 Wasmtime 加载的引擎模块 | ✅ | `engine/_build/wasm/release/build/cmd/engine/engine.wasm`（374,613 B，含 dom/html/css/style/layout/render/scene/位图文本）；`export memory` + `_start` |
| 2 | 自定义 `hn:os` 导入可用（无需组件模型/C FFI） | ✅ | MoonBit：`fn f(buf: FixedArray[Byte], len: Int32) = "hn:os/..." "..."` + `#unsafe_skip_stub_check` + `#borrow`；实测 import `hn:os/app {page,asset,width,height}`、`hn:os/diag {log}`、`hn:os/frame {present}`、`hn:os/time {now_ms}`、`hn:os/event {poll}` |
| 3 | guest 线性内存 `(ptr,len)` 可由宿主直接读写 | ✅ | `#borrow(FixedArray[Byte])` 在 wasm 中为 i32 地址；host 用 `wasmtime_caller_export_get(caller,"memory",6,&item)` + `wasmtime_memory_data` 读写；页面 6,029 B / `card.ppm` 950,415 B / 1280×880×4=4,505,600 B 帧全部正确传输 |
| 4 | 薄宿主可运行引擎并出 PNG | ✅ | `host/build/hn-host`：22.6 MB（static libwasmtime 21.5 MB）；`--page demos/pseudo3d/showcase.html --out demos/pseudo3d/screenshots/showcase.png` → PNG 1280×880 |
| 5 | 薄宿主可用 MoonBit native 编写（C shim 绑 Wasmtime C API） | ✅（host-spike） | `host/moonbit/`：`moon build --target native` + `native-stub` C shim + `cc-link-flags` 链接 `libwasmtime.a`；MoonBit native 宿主 22.7 MB，产物 PNG 与 C 宿主逐字节一致；详见 `docs/phase0-host-spike.md` |
| 6 | HTML+CSS 超集解析/级联引擎可用 | ✅ | 自研 `@dom/@html/@css/@style`：showcase 59 元素 0 诊断；`.tilt-card` transform/`preserve-3d`、`.page` 渐变、flex 布局全部正确；`moon test --target native ./dom ./html ./css ./style` 33/33 通过 |
| 7 | 垂直切片：HTML+CSS → 布局 → 画布 → 3D → PNG | ✅ | 同一份 6 KB HTML 渲染出 `demos/pseudo3d/screenshots/showcase.png`：2 张 CSS 3D 卡 + 图像网格 + 立方体场景 + 2D 排版/文本；`paint_ms` 首帧 91 ms（含 3 份 PPM 解码 + 2.5 MB 纹理） |
| 8 | 无 JS / 无 WebView | ✅ | 引擎不链接/不执行 `<script>`；host 只做 Wasmtime+`hn:os`；渲染全部在 wasm 内完成（软光栅 + 3D） |

## 2. 实测数据（2026-12-17 本机，Apple M4 / macOS arm64；wasmtime 48.0.2）

### 2.1 宿主/启动/内存
- `hn-host` 22.6 MB（静态 `libwasmtime.a`）；MoonBit native 宿主 22.7 MB；动态链接对照：54 KiB + 21.5 MB dylib（未纳入默认构建）。
- showcase 单帧：host 总 202 ms = wasm 读取 0.1 + 编译 47.5 + 实例化 0.1 + 引擎 run 96.8（解析/级联/布局 ~1 ms；首帧 paint 91 ms，含加载+解码 3 份 PPM 与首帧纹理构建）+ PNG 编码 56.8；RSS ≈ 67 MB。
- 空载基线（host-spike）：C 宿主 guest 960×600→PNG wall 中位 34.6 ms、in-host 29.1 ms（JIT 3.0 / run 15.0 / PNG 10.1）、RSS 18.5 MB；MoonBit 宿主 36.3 ms / 18.3 MB；`--help` 8.5 ms / 1.5 MB。详见 `docs/phase0-host-spike.md`。

### 2.2 引擎内耗时（wasm release）
- showcase：parse 0 ms / style 1 ms / layout 0 ms / 首帧 paint 91 ms（含 3 份 PPM 解码约 2.5 MB；`card.ppm` 950 KB、`mesh.ppm` 806 KB、`cube.ppm` 786 KB）。
- bench 页（1280×880；1 张 CSS 3D 卡 + 1 个 40×26 图片网格 + 1 个立方体场景）：`hn-bench=120` 稳态 **32.2 ms/帧（31 fps）**；其中首帧 62 ms（含资产加载）。分项（此前无背景缓存时）：卡 ≈11 ms、网格 ≈9 ms、立方体 ≈4.7 ms、整页背景/文本 ≈13.6 ms → 背景缓存后背景约 7 ms。
- 2000 卡（122 KB / 2007 元素，parser-core debug native 基准）：HTML parse 2.85 ms + cascade 30.95 ms ≈ 33.8 ms；重 2000 卡（308 KB / 8008 元素）≈ 79.6 ms（debug；wasm release 未单独测，见 §4 未验证）。

### 2.3 伪 3D 组件 raw 基准（render-3d；wasmtime CLI，release，warmup 2 + 24 帧）
| 用例 | wasm ms/帧 | FPS | native ms |
|---|---:|---:|---:|
| tilt_card 800×600（缓存卡面，3 层） | 30.4 | 32.9 | 11.3 |
| image_mesh 640×360 32×24 lit | 19.8 | 50.6 | 10.1 |
| image_mesh 800×600 32×24 / 64×48 / 96×72 lit | 39.7 / 42.3 / 46.3 | 25.2 / 23.6 / 21.6 | 19.3 / 19.6 / 23.8 |
| cube 640×360 / 800×600 / 1280×720 | 9.1 / 24.3 / 37.8 | 109 / 41 / 26.5 | 3.6 / 10.0 / 14.6 |
| scene 640×360 / 800×600 / 1280×720（3,077 tris） | 26.1 / 59.8 / 96.6 | 38 / 17 / 10 | 11.7 / 26.4 / 42.4 |
| css_layer 800×600 rotateY 24° / 64° | 11.7 / 6.3 | 86 / 160 | 4.8 / 2.6 |

→ 瓶颈是填充率 × 光照/纹理（网格 32×24→96×72 仅 +17%；受光比无光 +67%）；**全页 1280×880 组合场景 31 fps，未达 60 fps**；640×360 的 cube 109 fps / mesh 50 fps / CSS 层 86–160 fps。完整数据与优化路线见 `spikes/3d/README.md` 与 `docs/pseudo3d-baseline.md`。

## 3. 测试与可复现命令
```bash
# 引擎模块（纯逻辑，native 单测）
cd engine && moon test --target native          # 54 passed / 0 failed（dom/html/css/style/render/scene）
# 引擎 wasm + 宿主
cd engine && moon build --target wasm --release  # engine.wasm + scene/bench/bench.wasm
host/build.sh                                     # C host + MoonBit native host（需 Homebrew wasmtime/libpng）
./host/build/hn-host --page demos/pseudo3d/showcase.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/pseudo3d/screenshots/showcase.png --width 1280 --height 880
./host/build/hn-host --page demos/pseudo3d/bench.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/pseudo3d/screenshots/bench.png --width 1280 --height 880
bash spikes/3d/run_bench.sh all                   # render-3d raw 3D 基准（native+wasm）
bash spikes/phase0/run_e2e.sh --no-build          # host-spike 114 项 e2e
```
- 测试套件：`moon test --target native` 54/54（parser-core 33 + render/scene 21）；`spikes/phase0/run_e2e.sh` 114/114（host-spike，独立）；`spikes/3d` 21 tests。
- 已知环境注记：native release 链接因本机缺 mimalloc 用 `MOONBIT_ALLOCATOR=system`（render-3d 脚本已设）；`cmd/engine` 标 `supported_targets = "wasm"` 后根级 `moon test --target native` 可跑。

## 4. 尚未验证 / 下一步（Phase 1–3）
- **真窗 + 输入**：当前只 headless PNG；`hn:os` 的 window/input/event 载荷尚未实现（`event.poll` 仅返回 quit）。下一阶段：macOS Cocoa 薄壳 + 指针/键盘/IME 事件；`hn:os/window.*`。
- **网络**：`hn:os/net`（DNS/非阻塞 TCP）+ wasm 内 HTTP/1.1 未做；TLS 首期不做。
- **文本栈**：当前 DOM 文本用内置 8×12 位图 ASCII（`cmd/engine/bitmap_font.mbt`），中文由图片资产承担；TTF/OTF/shaping/fallback/纯 wasm 文本栈未做（`hn:os/text` 过渡未接）。
- **CSS/HTML 全量**：自研 parser 覆盖常用子集（见 `engine/PARSER.md` §7）；未做 `@keyframes` 采样、calc()/Grid/伪元素/完整 html5lib 容错等。2000 卡 cascade 仍慢于 C99。
- **3D**：CSS 3D 仅接"perspective 容器 + `.tilt-card` → tilt_card 渲染器"（非通用逐元素 3D 合成）；OBJ 最小子集已实现但引擎未接；`<hn-scene>` 仅 cube 子集；3D 命中/动画时间轴未做；真实 GPU 路径未做。
- **性能**：全页 60fps 未达；优化路线：背景缓存（已做）、`render_scale`（能力已留，当前离屏分配/上采样反而更慢，需复用画布或换更快上采样）、SIMD v128、减少卡面阴影/层数、GPU 命令缓冲。
- **工程**：C99 旧引擎仍在仓库作 oracle；`engine/` 尚未接 agent CLI/daemon/`.hnapp`；无权限/沙箱模型（`hn:os` 目前全量注册）；Wasmtime 48.0.2 有 CVE，合入前升 48.0.11/51.0.1。
- **范围**：本期无 JS（17 个含 `<script>` 示例、3 个 JS 探针不在对等范围）；`<hn-md>`/Lottie/媒体/GIF/PNG 等富媒体未接。

## 5. 结论
- **基座可行性：通过。** MoonBit/wasm 引擎 + WASI P1 + `hn:os` + Wasmtime 薄宿主（C 与 MoonBit native 两种）在真实 HTML/CSS/布局/软光栅/3D 垂直切片上跑通；性能量级可接受，瓶颈清晰（填充率/文本/网络/窗口）。
- **可以进入 Phase 1**：先把"真窗 + 输入 + 文本/图片管线 + 现有示例对等"打通，再做网络/能力宿主/GPU；保持 C99 oracle 与 `HN_ENGINE` 回退直到对等。


## 6. M1 进展（2026-12-18 补记）

M1 真窗/输入/交互式伪 3D 已完成并通过验证，见 `docs/phase1-window-input.md`：宿主 e2e 146/146（含 cocoa_probe 61/61）、Phase 0 回归 114/114、引擎 native 57/57；`hn:os` ABI v0.2（window/event.next/interactive）、`--window`/`--events`、hover/active/focus、`hn-spin`/`hn-wave-speed` 动画、组件缓存均已落地。本机桌面锁屏，OS 级真实键鼠需解锁桌面人工验收；hover 稳态 33–45 ms/帧、动画 30–32 ms/帧（未完全达到 M1 的 hover ≤25 ms 目标，M4 性能继续）。
