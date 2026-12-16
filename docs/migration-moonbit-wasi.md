# html-native → MoonBit + WASM/WASI 迁移评估与方案

> 状态：**草案 v0.1（待评审）** · 日期：2026-12-16 · 仓库基线：`main@3470dbf`、`dev@ce3dbec`
> 范围：`main` / `dev` 的 **C99 引擎线（Neb）**；**不含** `dev` 尖端的 Pure-WebView P0/P1 与 `feat/genui-runtime` 的 P2a 试验（用户明确"核心仍然是 no-webview"）
> 口径：文档内"事实"均带证据（仓库 file:line / 官方 URL / 本机实测）；"建议"与"未验证"单独标注。实验均在 `/tmp` 进行，仓库只新增本文档。

---

## 0. 一页结论

**方向判断：值得做，但不能按"整体重写成 wasm + 最新 WASI + 全部 MoonBit"的字面方案做。** 建议收敛为一句话：

> **保留 native 宿主（窗口 / GPU / 系统字体 / IME / 媒体 / daemon / 系统能力），把引擎语义核心迁进 MoonBit → wasm 组件；用 WHATWG HTML5 解析 + hn 扩展层替换手写子集解析器；HTTP 走 `wasi:http`、系统信息走自定义 `hn:host` 能力；JS 运行时先复用 QuickJS、再评估 wasm 组件或纯 MoonBit 引擎；全程 no-webview。**

三条硬事实决定了不能"整体 wasm 化"：

1. **MoonBit 的 wasm 目标不支持 `extern "C"`**，FreeType、QuickJS、Cubism 等 C 库不能静态链进 MoonBit 组件（[MoonBit FFI 文档](https://docs.moonbitlang.com/en/latest/language/ffi.html)）；而窗口、系统字体、IME、视频解码、GPU 直呈、闭源 Cubism Core 只能留 native。
2. **WASI 只覆盖标准系统面**（http / sockets / fs / clocks / random / env）。CPU / 内存 / 电池 / 主机名 / 屏幕 / 窗口 / 字体 / 剪贴板 / 通知 / IME / 媒体 / GPU **都没有 WASI 标准**，必须自定义 host WIT；WASI 也没有网络白名单、重定向、代理、系统 CA 策略，这些必须宿主实现。
3. **"最新标准"目前是 WASI 0.3，MoonBit 组件已经能在 wasmtime CLI 上跑通 P3 async/HTTP（本机实测：P3 HTTP client 组件 180KB、async 导出 37KB），但 MoonBit 官方 WASI 基线仍是 0.2，且 wasmtime C API 不能驱动 P3 并发 / HTTP hooks**；本机 wasmtime 48.0.2 已落后多个安全修复（48 修复线 48.0.11、最新 51.0.1）。**施工基线建议 WASI 0.2.12 + wasmtime 48 LTS/51；P3 作为 Phase 0 的宿主嵌入 spike（需要 Rust 宿主或 C+Rust shim），WIT 按 0.3 可迁移设计。**

**哪些是真问题（迁移能解决）**

- 手写子集 HTML/CSS/协议面重复造轮子；JS 桥、HTTP、`sys://`、wasm3 等集成散落 C 代码；C 内存安全/工具链；无插件/组件边界；无沙箱/能力模型；平台适配各自为政；QuickJS 依赖 Homebrew 可选路径（非 vendored，跨架构产物没有 JS）。
- **MoonBit 生态已经能接住一部分**：`moonbit-community/html`（WHATWG HTML5，8,221/8,221 html5lib 用例）、`mizchi/css`（CSS tokenizer/selector/cascade/computed，1,343 测试）、`mizchi/crater`（布局/无头浏览器参考，WPT CSS layout 87.7%）、`mizchi/font`、`downdiness/js_engine`（纯 MoonBit JS 引擎，Test262 回归）等。**但它们都不是 hn 的 drop-in**：inline/CJK 排版、display list、上下文/事件/动画、hn 扩展仍要自己写。
- **JS 结论（实测）**：QuickJS-ng 0.18 编 wasm 后 1.0MB（O2）/714KB（Os），fib(30) 约为原生 1.2–1.4×；Boa 慢 13–16×、5MB；纯 MoonBit `js_engine` 兼容/性能仍不足首批替换。**保留 QuickJS、做成独立 WASI 组件（先 host 过渡）**，DOM/Canvas 经 WIT（跨组件 u32 调用 ~8.5ns、字符串往返 ~127ns 实测；按帧批量即可）。不重写 JS 引擎。

**哪些不是迁移能解决的（要单独立项）**

- 渲染质量（AA / 阴影 / 渐变 / 圆角裁切 / 3D / 网格 / TRIS）、布局完备度（Grid / 伪元素 / background-image / bidi / 表单验证 / ARIA）、增量布局/脏矩形、IME/候选窗、跨平台行为、JS DOM 兼容、性能/内存。
- **换语言不会自动修好这些**。当前"完全瞎写"不成立——display list 接缝、平台契约、host 注入、37 族探针、determinism 门禁、daemon 协议都是真实资产；准确说法是"**标准面在重复造轮子 + 集成/适配/安全债高**"。

**推荐路线（详见 §5）**

| 阶段 | 内容 | 周期（1–2 人 + AI） | 出口条件 |
|---|---|---|---|
| **Phase 0** | 并行 spike + 架构拍板 | 3–5 周 | 垂直切片 + 性能/体积/协议证据；go/no-go |
| **Phase 1** | 语义核心 MVP（parser/DOM/CSS/layout/paint-list/context/hit/事件/htmx） | 10–16 周 | 示例与探针对等；C 引擎作 oracle/回退 |
| **Phase 2** | 动画/表单/IME、JS、WASI 网络/系统/KV、能力清单/胶囊、组件化宿主 | 10–16 周 | macOS 可灰度；agent 协议兼容 |
| **Phase 3** | Canvas/Lottie/three/mesh/MD/fmt、Linux/Windows、WASI 0.3、增量布局、切默认 | 12–20 周 | 全量对等；C 引擎退役 |

- 工作量（粗估 ±50%，Phase 0 后校准）：**MVP 语义核心 6–10 人月（4–6 个月）**；**核心 macOS 对等 10–16 人月（1–2 人 + AI 约 6–10 个月，含 JS 6–10 人周）**；**全量 20–32 人月（12–20 个月+）**；只迁语义核心、runtime/平台留 native 约 6–9 个月。**这是架构迁移，不是质量跃迁。**
- **代价必须提前接受**：wasmtime 单文件 46MB、C API 制品约 12–15MB（压缩），宿主二进制预计从 1.6MB 涨到 **20–40MB**（需实测）；启动/内存/每帧跨 ABI 成本待测；当前 1.6MB 单文件、1.8MB idle、秒开的产品承诺会受影响。**若"单文件秒开"是硬约束，应重新评估"wasm 只承载应用/插件，引擎保持 native"或"MoonBit native 引擎"**（§5.5）。

**待拍板**：见 §8（范围、HTML 超集定义、WASI 0.2/0.3、宿主语言、体积预算、JS 沙箱、光栅归属、分支处置）。

---

## 1. 背景与范围

### 1.1 分支事实（2026-12-16 实测）

| 分支 | 提交 | 内容 |
|---|---|---|
| `main` | `3470dbf` | C99 引擎线（Neb）；README 声明"全部 C99、无 WebView、无 Swift"；37 族探针，约 1,300 断言；75 个 HTML 示例 |
| `dev` | `ce3dbec` | 在 C99 线之上 52 个提交：freeze 三层、htmx parity、项目模式、`hn build/pack`、persist v2 等 **C99 新特性** + 尖端两个 **Pure-WebView 转型 P0/P1** 提交（2026-11-20） |
| `feat/genui-runtime` | `de13a2e` | Pure-WebView P2a 常驻画布宿主；`freeze/webview-pivot` 标记 |
| 本次范围 | — | 用户："dev 和 mian 分支以 C 99 引擎为核心的点"、"核心仍然是 no-webview" → **WebView P0/P1/P2a 不在迁移范围**；基线建议见 §1.3 |

### 1.2 为什么会有 WebView 试验（必须正视）

`dev:docs/positioning-webview-pivot.md` 记录 2026-11-20 的裁决：自研渲染维护成本过高（"每补一个观感能力（模糊文字阴影/多层阴影/backdrop-filter/字体面/纹理底图）都要在 2–3 个后端逐像素对齐"、"大概可能需要改一下定位了…自己做还是太麻烦了"），于是 P0/P1 把画板换成 WKWebView，保留 daemon / 胶囊 / 窗口语义。

现在用户要求 **no-webview** 并迁移 MoonBit + WASM/WASI——等于重新选择"自研渲染"路线。迁移方案必须回答：**凭什么这次维护成本可控？** 本方案的回答：

1. 渲染/文字/媒体**继续留 native 复用**，不重写、不搬 wasm；
2. HTML5/CSS/布局/字体**尽量复用 MoonBit 生态与一致性测试**，不再手写标准面；
3. 用 **WIT/组件/能力模型**处理集成与扩展，而不是继续加 C glue；
4. **明确不做完整网页兼容**，只做 hn 语义 + HTML5 解析（§3.4）。

若这四点不成立，WebView 试验背后的成本动因仍在，迁移会重蹈覆辙。

### 1.3 基线建议（分支卫生）

- **冻结 WebView 转型**：`dev` 尖端 P0/P1 与 `feat/genui-runtime` P2a 标记 `frozen/abandoned`（或保留为独立实验线），不进入迁移基线；`hnweb_wk_macos.c`、WebView 桥等不合并。
- **统一 C99 基线**：`dev` 的 C99 新特性（freeze、htmx parity、project mode、persist v2、pack）是真实能力，不应丢。建议从 `dev` 的 WebView 前提交 `3488f45` 拉迁移分支，剔除/不合并 `54bb0f4`、`ce3dbec`；或在 `main` 上 cherry-pick `3488f45` 的非 WebView 改动。**不要让 main 与 dev 各迁一份。**
- 迁移分支建议：`feat/moonbit-wasi`；目录：`engine-mbt/`（MoonBit 组件）、`host/`（native 宿主 / WIT 适配）、`wit/`、`tests/parity/`；旧 C 引擎保留为 oracle。

### 1.4 术语（与用户表述对齐）

| 用户表述 | 本文定义 | 备注 |
|---|---|---|
| "moonbit 的技术方案迁移" | 引擎语义核心（HTML/CSS/DOM/布局/绘制指令/事件/动画/htmx/JS 桥）用 MoonBit 重写并编译为 wasm 组件；native 宿主保留 C（或 C + Rust shim） | 不等于"全部代码 MoonBit"；宿主可后续再评估 |
| "wasm 容器 hn 应用" | hn 宿主内嵌 Wasmtime（或等价 runtime），以 WASI 组件 + 能力清单运行引擎/应用；分两级：**引擎容器**（先）与**应用容器**（后） | 不是 Docker/OCI；是组件模型能力容器 |
| "HTML 超集解析器" | WHATWG HTML5 合规解析（tokenizer/tree construction/错误恢复/实体/foreign content）+ hn 扩展层；**不新增 tokenizer 语法** | "超集"≠网页兼容；CSS/布局/JS/DOM API 另立支持矩阵 |
| "网络请求通过 WASI 直接对接系统" | HTTP 走 `wasi:http`（host 实现；TLS/代理/CA 由 host）；裸 TCP/UDP 走 `wasi:sockets`（默认不授予）；"直接"指 guest 用标准接口而非 C glue，仍经 host 中介 | WASI 没有白名单/重定向/超时策略，host 必须实现 |
| "获取系统信息" | 自定义 `hn:host/system-info`（CPU/内存/磁盘/uptime/host/battery）+ WASI clocks/random/env；WASI 无系统指标标准 | `sys://` 保留为页面 URI，映射到类型化 WIT |
| "js 的解析运行时" | 两种解读：A) 完整 JS 引擎（`<script>`/eval/DOM/事件/定时器/fetch）；B) 轻量 JS 解析/表达式求值（`dev` 的 `hx-vals/hx-headers js:`、模板表达式）。本文主推 A + 按需 B | `main` 当前无 `js:`；`dev` C99 线有（QuickJS 全局求值）；"引入"应理解为"把 JS 运行时作为正式组件/边界"，而非从零写引擎 |
| "no-webview" | 不使用 WKWebView / WebView2 / WebKitGTK / Chromium 等系统或内嵌浏览器引擎；渲染继续自研（display list + native 光栅/GPU） | 复用 HTML 解析器/CSS/JS 库不违反；整体换 crater/Servo 会改变产品形态，不在推荐内 |

**非目标（本方案明确不做）**

- 把窗口/GPU/系统字体/IME/视频/媒体/Cubism 搬进 wasm；把 native 宿主整体重写成 MoonBit（宿主可保留 C，目标态可用 C+Rust shim 或全 Rust）。
- 渲染任意真实网页/对齐浏览器兼容（Web 平台全量）；做 WebView/Chromium/Servo/CEF 封装。
- 把 wasm 容器做成 Docker/OCI 式通用容器；用 wasm 重写全部富媒体后端。
- 一次 big-bang 重写；在 Phase 0 证据不足时直接切换默认引擎。
- 从零写完整 JS 引擎、HTML5 parser 或字体 shaping 库。

---

## 2. 现状审计：什么是资产，什么是债

### 2.1 体量与结构（`main` 实测）

> 行数为 `wc -l` 实测（2026-12-16）；引擎含 1,424 行 C++ 画布后端，故"全量 C99"是近似说法。

| 层 | 行数 | 组成 |
|---|---|---|
| 引擎 `Sources/CHtmlNative/` | **28,122** | 语义核心 ~12.5k：`hn_html` 708、`hn_css` 748、`hn_style` 1,889、`hn_layout` 1,737、`hn_paint` 2,654、`hn_context` 2,724、`hn_theme` 219、`hn_arena` 50、`hn_internal.h` 914、`include/hn.h` 832；光栅/GPU/Canvas ~6.0k：`hnsoft` 2,139、`hn_cairo` 1,031、`hn_gpu` 1,246、`hn_canvas_cg.cpp` 1,034、`hn_canvas_ity.cpp` 390；富媒体/扩展 ~9.4k：`hn_canvas` 714、`hn_lottie` 2,216、`hn_three` 1,420、`hn_mesh` 419、`hn_cubism` 659、`hn_media` 412、`hn_gif` 567、`hn_png` 471、`hn_md` 1,044、`hn_fmt` 678、`hn_json` 316、`hn_pe` 175、`hn_wasm` 183 等 |
| 运行时 `rt/` | 5,606 | `hn_rt.c` 4,173（文档生命周期/htmx/sys:// 桥/QuickJS/定时器/事件/GPU 槽）+ `hn_http.c` 496 + `hn_sys.c` 501 |
| 平台 `platform/` | 5,491 | `hnp_macos.c`、`hnp_linux.c`、`hnp_headless.c`、`hnp_media_macos.c`、`hnp_gpu_metal.c` + 契约头 `hn_platform.h`（510 行） |
| 应用 `app/` | 876 | `hn_app.c` 唯一主循环（开窗/热重载/几何记忆/呈现动效/--shot/--probe） |
| 测试/工具 | — | 37 个 `*_probe.sh`，C 侧 `check*` 919 处 + shell `ck` 321 处 ≈ 1,300+ 断言；75 个 HTML 示例；`build-multiplatform.sh` 跨架构确定性门禁 |
| 产物 | — | `hnapp-macos-arm64` 1.56MB、`hn-daemon` 1.46MB、`hncore` 440KB；文档基线：daemon idle 1.8MB、app 11.7MB |

### 2.2 必须保留的架构资产

| 资产 | 证据 | 为什么不能丢 |
|---|---|---|
| **display list 接缝**：14 类 `HN_CMD_*`（`hn.h:57-187`） | `hnsoft` / `hn_cairo` / `hn_gpu` 三后端消费同一列表；`gpu_probe` 逐像素对账；`docs/adr-001-renderer.md` 记录决策 | 渲染器可替换；迁移后作为 wasm 引擎 → native 宿主的交付契约；也是确定性/回归的抓手 |
| **平台契约 + 依赖倒置**：`hn_platform.h` ~15 函数 + `hnp_gpu_host` 原语表 + `hn_text_backend`/image/asset/media 注入 | 引擎不 include 平台头；换平台=换链接的 `hnp_*.c`；host 能力可注入 | 迁移后 native 宿主继续实现同一语义，只是接口换成 WIT |
| **探针与确定性**：37 族/约 1,300 断言；`-ffp-contract=off` 跨架构布局逐字节一致；`freeze_l2_probe` 位级对照 | `tools/*_probe*`、`docs/roadmap.md` §1.1/§1.3 | 迁移的对等 oracle；新引擎必须跑同一语义集 |
| **agent 协议**：Unix socket JSON-lines + `hn` CLI（open/update/close/list/dump/text/event/shot/eval/dom/persist/restore/resident） | `tools/hn_daemon.c`、`tools/hn_cli.c`、`README` 宿主协议段 | agent 生态入口，迁移不能破坏；window 应用当前 `eval/shot/text/event` 不支持，迁移后可统一（§4.4） |
| **胶囊/窗口语义**：`.hnapp`、透明/无边框/桌宠/层级/跨空间/点击穿透/几何记忆/画刷呈现 | `README`、`docs/platforms.md` | 产品差异化；迁移后由宿主保留 |
| **极小体积 / 秒开 / 零依赖** | 1.56MB app；daemon idle 1.8MB；空转 CPU 0% | 产品承诺；wasm 容器会冲击它（§3.3） |

### 2.3 真实技术债（"生态/适配有问题"的证据）

**A. 标准面重复造轮子，且子集不完整**

- HTML：`hn_html.c` 708 行手写扫描 + 宽松栈，自认"有意不做错误恢复对齐浏览器"（`hn_html.c:6-7`）。实测：`<p>a<p>b` / `<ul><li>a<li>b` 不隐式闭合；`<p>hi<div>` 不自动闭合；无 table foster parenting / 隐式 tbody；`<textarea><b>` 把 `<b>` 当元素（应 RCDATA 文本）；`<template>` 当普通元素；`<svg><circle>` 无 foreign content；命名实体仅约 60 个（`hn_html.c:105`），`&NotEqualTilde;` 原样保留。
- CSS：`hn_css` 只有子集语法 + 规则表；`hn_style` 用 `switch` 解释声明（`hn_style.c:622`）；无 `@supports/@layer/@container/@font-face/:is/:where/:has`；媒体仅 min/max-width。
- htmx：`main` 仅 `hx-get/post/target/swap/trigger`；`dev` C99 线扩展到 `hx-put/delete/patch`、`hx-select/include/vals/headers/confirm/push-url`、`swap` 延迟、`hx-vals/hx-headers` 的 `js:` 前缀（QuickJS 全局求值，`dev:rt/hn_rt.c:713`）——迁移基线要包含这些语义。
- 无 html5lib/WPT 套件、无整页 golden PNG 基线（只有探针内像素断言与同文档重复截图一致）。

**B. 系统面/运行时集成散落 C，且随平台漂移**

- HTTP：`hn_http.c` 496 行，dlopen libcurl/WinHTTP；`HN_FETCH_ALLOW` **缺省全放行**（`rt/hn_http.c:92-94`）；20s 超时、10MB body、5 跳重定向、逐跳重查白名单、禁 HTTPS→HTTP 降级（`hn_http.c:18-20, 237-295`）。这些策略目前是"好行为"，但没有任何标准边界承载，换宿主容易静默丢失。
- `sys://`：`hn_sys.c` 501 行，POSIX `sysctl`/IOKit/`statvfs`/`gethostname`/AppKit dlopen；路由与 HTML 片段混在一起。
- QuickJS：**外部 Homebrew 依赖**（`tools/build-multiplatform.sh:195-206` 探测 `/opt/homebrew/opt/quickjs`，实测 `libquickjs.a` 999KB；README 口径 ~2.6MB），未 vendored；交叉/无 Homebrew 产物没有 JS。JS 桥约 30 个全局函数（39 处桥实现）+ 三份 JS glue（`rt/hn_rt.c`）；DOM 走 id/字符串/JSON；无内存/栈/中断限额；`js_scopes` 静态 32 槽不释放；许可实为 MIT（README 写 Zlib 有误）。
- wasm3：纯计算导出（`hn_wasm.c`，32 槽，无 WASI）；`hnWasmLoad/Call`。
- 平台对等：新架构无 `hnp_win32`；daemon POSIX-only；Linux 真媒体/GPU 为路线图/合成；`docs/platforms.md` 矩阵逐格标注。

**C. 安全/能力模型缺失**

- 无显式沙箱（`docs/roadmap.md:360-384`）；`HN_FETCH_ALLOW` 缺省全放行；`.hnapp` 未签名且 restore 执行内联脚本（`tools/hn_daemon.c:1066-1129`）；daemon socket 无 peer 鉴权；`sys://` 暴露 CPU/内存/电池/hostname/剪贴板/通知/open。
- WASI **不会自动修好这些**；自定义 host import 才是主要能力面（§4.6）。

**D. 性能与布局债**

- 2000 卡 196KB 文档：parse ~4ms、layout ~11.7ms、paint ~15.5ms（native C，2026-10-13 基线，`docs/roadmap.md:88-106`）；16.6ms 预算本就不宽裕；每次变化全量重排（增量布局/脏矩形未做）。
- 手写光栅实现若干妥协（阴影近似、圆角裁剪、PNG 无压缩）仍需 cairo 补；多后端逐像素对齐成本高（WebView pivot 动因）。

### 2.4 对"完全瞎写"的客观判断

| 判断 | 证据 |
|---|---|
| **合理自研，不应丢** | display list 语义、布局语义（inline/CJK 换行/flex/absolute/3D）、命中/事件/滚动/动画/表单、hn 扩展（include/直染/hx/manifest）、平台契约与 GPU 原语、软件光栅（确定性 oracle/CI）。这些没有现成等价物，且是产品差异化。 |
| **确应交给生态/标准** | HTML5 tokenizer/tree construction、CSS Syntax/选择器/级联/计算样式主体、字体解析/shaping（HarfBuzz/mizchi-font）、图像解码、WASI fs/clock/random/http/sockets、JS 引擎、组件模型。 |
| **必须自定义 host** | 窗口/IME/剪贴板/通知/GPU/媒体/系统信息/资产访问；WASI 不提供。 |
| **换语言不会自动解决** | 渲染质量、布局完备度、增量布局/脏区域、IME/候选窗、跨平台行为、JS DOM 兼容、性能/内存。**不要把迁移当质量提升来卖。** |

---

## 3. 逐项评估用户提案

**评估记分卡（先给结论，细节见 3.1–3.7）**

| 提案 | 判断 | 必须修正/补充 |
|---|---|---|
| MoonBit 作为目标语言 | ✅ 适合引擎语义核心；⚠️ 不适合首阶段重写宿主 | 只用 `--target wasm` 做组件；无 C FFI；避开 `@env`/core async/`println`；string UTF-16；pin 0.x 工具链/依赖 |
| wasm + WASI 最新标准 | ✅ 方向对；⚠️ "最新 = 0.3" 需拆成 guest/host 两层 | guest P3 已通；C API 不能驱动 P3/无 hooks；0.2.12 施工基线 + Rust 宿主/shim 做 0.3 宿主侧 spike；wasmtime 升 ≥48.0.11/51.0.1 |
| wasm 容器 hn 应用 | ✅ 可行；⚠️ 宿主必须保留；成本真实 | 引擎容器先于应用容器；C99+C API → C+Rust shim（或全 Rust）；二进制 20–40MB、启动/内存需预算；no-webview 不变 |
| HTML 超集解析器 | ✅ 可复用 MoonBit WHATWG 实现；⚠️ "超集"≠网页兼容 | 复用 `moonbit-community/html` + hn 扩展层；`<include>` 改 loader；CSS 同阶段；HTML5 行为差异做兼容开关/差分；不自研 parser |
| WASI 网络 + 系统信息 | ✅ HTTP 可走 wasi:http；⚠️ 系统信息/策略/异步必须自定义+宿主 | 系统指标自定义 `hn:host/system-info`；allowlist/redirect/TLS/proxy/限额用 host hooks/适配层；M0 网络异步桥；`sys://` 保留 URI、类型化 WIT |
| "JS 解析运行时" | ✅ 保留 QuickJS；⚠️ 放置/沙箱/表达式语义要定 | quickjs-ng 独立 WASI 组件（native host 过渡）；DOM 经 WIT + 按帧 batch；不重写 JS 引擎；`dev` 的 `hx-vals js:` 保留 QuickJS 语义；js_engine 后手 |
| no-webview | ✅ 明确守住 | 写成 ADR/CI 约束；不引入浏览器引擎；但也要接受"不追网页兼容"的范围约束（否则成本/矛盾） |

**总评：有条件推荐**——先做 Phase 0（3–5 周）验证 S1/S2/S5 三个最大未知，再按阶段推进；不建议一次性重写，也不建议在体积/启动预算未定前承诺"全 wasm"。若痛点只是 HTML5 合规，B2 更省；若真实目标是 wasm 容器，B1（C→wasm 先行）更快；详见 §5.5。

### 3.1 MoonBit 作为目标语言

**事实（本机实测 + 文档）**

- 工具链：`moon 0.1.20261104 (940aa18)` / `moonc v0.10.20+65efd5b93`；target：`wasm / wasm-gc / js / native / llvm / all`。`--target wasm` 产出 wasm32-wasi **p1 ABI** 模块（实测 import `wasi_snapshot_preview1.fd_write`）；`--target wasm-gc` 用宿主 GC（实测 `println` 走 `spectest.print_char`，wasmtime 不能直接运行）。
- **组件只能用 `--target wasm`（wasm1）**：`--target wasm-gc` 的组件构建触发 moonc ICE `Key_not_found("$moonbit.gc.malloc")`，且输出依赖 `spectest.print_char`；wasm-gc 仅 `moon run` 可跑。`moonbitlang/core/async` 也明确 "wasm-gc backend is not supported"。
- **组件模型路径成立（实测）**：`wit-bindgen moonbit` → `moon build --target wasm --release` → `wasm-tools component embed --encoding utf16 --world ...` → `wasm-tools component new`。纯 WIT 组件**不需要 adapter**；最小 adder 组件 3.2KB、echo（CJK/string）5.5KB、P2 HTTP+env/clocks/random 43KB、P2 fs+TCP+DNS 34KB、P3 HTTP client 180KB、P3 async export 37KB。**P2 与 P3 均在 wasmtime 48.0.2 CLI 跑通**（见 §3.2）。
- **关键坑**：字符串编码必须 `--encoding utf16`（MoonBit String 是 UTF-16；漏掉时 `utf8-len("你好")` 返回 12 而非 6）；`wit-bindgen-cli 0.64.1` 移除了 `--derive-show`（改 `--derive-debug`），生成结构/教程已过时；只有 P1 库才需要 `--adapt`（adapter 不随 MoonBit 分发，需自取）；`embed + wasi:cli/command + adapter` 路径实测失败，不要组合。
- **组件内不能用 `println`、`@env`、`moonbitlang/core/async`**：分别依赖 `spectest.print_char`、`__moonbit_fs_unstable`/`__moonbit_time_unstable`、`moonbitlang/async` 宿主 ABI（44 项 import），Wasmtime 均满足不了。日志用 `wasi:cli/stdout` 或自定义 `hn:log`；时钟/随机/args/env 一律走 WIT；异步走 **P3 WIT async**（实测可用）或 P2 阻塞/poll。`@env`/core async 只在 `moon run`/moonrun 下可用，**引擎代码不要用**。
- **无 C FFI**：MoonBit wasm 后端不支持 `extern "C"`（FFI 文档 + 报错 E4156）；`externref` 是宿主引用；无法静态链 QuickJS/FreeType/Cubism。C 复用只在 native（`extern "C"`、`.a`、stub）。组件内快速路径是 WIT/内联 wasm 导入；跨 FFI 的 String/Bytes/FixedArray 是 RC 对象，需注意生命周期。
- 语言/工程：模式匹配/ADT、trait/泛型、错误处理、测试/benchmark/coverage、`moon check` 快；`String` 是 **UTF-16**，而当前引擎大量使用 UTF-8 字节下标（text run/caret/表单编码）——**需要统一索引口径**，是实际移植成本。线性 wasm 用 Perceus RC、wasm-gc 用宿主 GC；DOM 宜索引/arena 化，避免 parent 成环与 RC 抖动。
- 性能/构建（实测）：35k LOC/1,000 文件/100 包 release wasm 构建 2.57s、增量 0.04s；fib(35) wasm 0.053s vs native 0.036s（含进程启动，约 1.5×）；hello release 2.5KB。**但 HTML5 parser 2000 卡/625KB 175ms（约 C 子集 14×）**（§3.4）——大代码库编译没问题，算法/分配模式才是风险。SIMD：`moonbitlang/core/v128`（experimental）可编；**无标准线程 API**，async 是单线程协作式（wasm 版还依赖 moonrun 宿主线程池），不能作为并发基座；调试 `-g` 仅加 name 段（无 DWARF），源级断点/profiling 待验证。
- 生态波动：0.10.14→0.10.20 约两月；0.10.19 起旧 `moon.mod.json` 被拒（实测 `mizchi/wasi` 因此装不上）；多数包 0.x；**必须 pin 工具链 + 锁版本 + vendor**。

**MoonBit 生态可用件（2026-12-16 `moon search`/安装实测）**

| 需求 | 包 | 状态/证据 | 采用建议 |
|---|---|---|---|
| HTML5 | `moonbit-community/html@0.2.5`（Apache-2.0） | WHATWG tokenizer/tree builder/serializer；6,636 tokenizer + 1,585 tree = **8,221/8,221** html5lib；23 插入模式、2,231 实体、SVG/MathML；自述不含 fragment 与非 Data 初始态；~18k 行源 | **采用**；补 fragment/WPT/性能；Apache-2.0 可商用 |
| CSS | `mizchi/css@0.8.3` | tokenizer/selector/cascade/computed/style/animation；约 35k 行源 + 15k 测试、1,343 测试、WPT fixtures；支持 MoonBit 0.10.20 | **采用主体 + hn 扩展层**；以 `css_probe` 115 断言校验 |
| 布局 | `mizchi/crater`（Taffy 移植，44k 行/437 测试；WPT CSS layout 87.7%）、`yoga-mbt`、`mizchi/layout` | 无 inline/CJK 硬断/3D/文本测量；crater 不是 hn drop-in | **参考算法/测试**；hn 布局语义仍自研（6–10 人月） |
| 字体/文本 | `mizchi/font@0.8.1`（TTF/OTF/CFF/WOFF/WOFF2/TTC、OpenType shaping、BiDi、竖排、光栅/atlas）；`harfbuzz@0.2.0` | 0.x；未验证 CJK 质量/性能 | 第一阶段留 host；第二阶段评估 wasm shaping/bidi 与确定性 |
| 图像/光栅 | `mizchi/image@0.5.0`、`tiny-skia-moon@0.2.3`（BSD-3，AA/混合/渐变/路径） | 可作 headless/CI 软光栅备选 | 图像可迁；主渲染仍 host |
| WASI | `peter-jerry-ye/wasi@0.25`（p1）、`mizchi/wasi@0.1.2`（p2 绑定，当前装不上） | 也可直接用 `wit-bindgen moonbit` 生成 WIT 导入（本机已验证 wasi:http 0.2） | 用 wit-bindgen 直连 WIT；不依赖第三方 wasi 包 |
| JS | `downdiness/js_engine@0.10.1`（纯 MoonBit，tree-walking，Apache-2.0，Test262 strict 98.7% 通过/执行、76.6% 通过/发现；9★；本机 wasm 构建失败、JS 目标 fib30 8,973ms）、`justjavac/quickjs`/`unmbt/quickjs`（native-only 绑定） | QuickJS-ng C→wasm 已验证 714KB–1MB、1.2–1.4× native；js_engine 性能/兼容性暂不足首批替换 | 保留 QuickJS；js_engine 作为 Phase 3/轻量/表达式候选（§3.6） |
| 包管理 | `mizchi/moon_component`（组件构建辅助，2026-11-30 v0.5.6，resource 支持实验性） | 第三方工具；主路径仍是 wit-bindgen + wasm-tools | 可选；不要把关键路径押在单一第三方工具 |

**评估结论**：MoonBit 适合承接引擎语义核心；组件模型 + P2/P3 WASI 已在 wasmtime CLI 上实测跑通，生态比"没有生态"的旧印象强得多（HTML5/CSS/布局参考/字体/JS 都有 0.x 可跑件），但**没有可直接替换 hn 的一体化引擎**；自定义 WIT host 导入、宿主嵌入器（尤其 C API/P3 并发）、CJK/布局性能、0.x 波动仍需 Phase 0 验证。宿主平台层不应在第一阶段用 MoonBit 重写。

**替代语言提醒**：若"生态"是首要目标而非 MoonBit 战略，Rust 在 wasm/component/WASI/wasmtime/QuickJS/HTML/CSS 生态上更成熟（但同样没有 hn 的 inline/CJK/display list）。选 MoonBit 是对其语言/工具链/生态的战略下注，决策应显式化；本方案按"已决定用 MoonBit"继续设计。

### 3.2 wasm + WASI 最新标准

**事实（标准与运行时，2026-12）**

- WASI 最新 **0.3.3（2026-12-08）**；0.3.0（2026-06-11）引入原生 async（`async func`、`stream<T>`、`future<T>`，移除 `wasi:io`），worlds：`wasi:cli/command`、`wasi:http/service`、`wasi:http/middleware`；sockets 合并为 `types` + `ip-name-lookup`；clocks 改名 `system-clock`/`instant`；filesystem 近全 async。[wasi.dev/releases/wasi-p3](https://wasi.dev/releases/wasi-p3)
- 0.2 线 **0.2.12（2026-06-02）**；官方口径"stable, superseded by WASI 0.3 but still widely supported"。[wasi.dev/releases/wasi-p2](https://wasi.dev/releases/wasi-p2)
- 本机 wasmtime **48.0.2（2026-09-10）**：内嵌 0.2.12 + 0.3.0；CLI `-S p3` 默认开、`-S http` 需显式；`-S inherit-network`/`tcp`/`udp` 控制 sockets（默认拒地址/DNS）；`wasi:keyvalue` 是 0.2.0-draft 且 in-memory（不持久）；`wasi:config` 是 rc。**48.0.2 不是安全版本**：48.0.6 修 component-async panic、48.0.10 修 Windows fs 沙箱逃逸、48.0.11 修复线、最新 51.0.1（2026-12-04）；另有 2026-11 的 wasi-http p3 CVE（48.0.7/49.0.4 修复）。**必须 pin ≥48.0.11 或 51.0.1，并建立升级节奏。**
- **WASI 能/不能**：
  - 有标准：`wasi:http`（0.2 `outgoing-handler`+`types`；0.3 `client`+`types`）、`wasi:sockets`、`wasi:filesystem`、`wasi:clocks`、`wasi:random`、`wasi:cli/environment`（args/env/cwd）。
  - **无标准**：CPU load、内存、电池、hostname、OS/arch、uptime、磁盘余量、屏幕/workarea/scale、IME、字体、剪贴板、通知、open-url、媒体、GPU、窗口——全部自定义 host WIT。
  - **WASI 不包含网络策略**：白名单、重定向、HTTPS→HTTP 降级阻断、私网/SSRF 拦截、超时/大小限额、代理、系统 CA。wasmtime 默认 outgoing 实现是 tokio + rustls + 内置 webpki-roots + hyper HTTP/1.1，**不跟随重定向、不走代理、默认 600s 超时**；策略只能经 `WasiHttpHooks`（Rust API）或自写 host 实现。**迁移不会自动继承 `hn_http.c` 的现有语义。**
- **MoonBit 的 WASI 支持（实测更新）**：官方语言表把 MoonBit 列在 **0.2**；但本机用 `wit-bindgen 0.64.1` 已验证 **P3** 也可跑：
  - P2：`wasi:http@0.2.8` outgoing-handler 成功（GET 200/404、100KB body、CJK）；`wasi:filesystem` 读、`wasi:sockets` TCP+DNS、clocks/random/env 成功；需 host `-S http=y` / `-S inherit-network=y` / `-S allow-ip-name-lookup=y`。
  - P3：`wasi:http/client@0.3.3` async 组件（180KB）在 wasmtime 48.0.2 CLI 上 `fetch-text` 成功返回 `status=200; bytes=30; body=...`；async export `ping`（37KB）成功。**guest 侧 P3 async/stream/future 链路可用**；仍需验证宿主嵌入（C API 不行，Rust `run_concurrent` 未跑）、取消/背压/长期稳定性；注意组件用 `@0.3.3` 而 wasmtime 48 内嵌 0.3.0，canonical 版本兼容需 pin 并实测（本次能跑通，不等于版本策略已定）。P2/P3 incoming-handler 未跑。
  - 异步组件核心模块会 import `[async-lift]`/`[task-return]`/`waitable-set-*` 等 canonical builtins，由 wasm-tools 自动处理；wit-bindgen 生成 `async-core` 运行时（P3 组件体积增至 180KB）。
- **wasmtime 嵌入**：
  - Rust 宿主（`wasmtime` crate + WIT `bindgen!`）支持 P3 `run_concurrent`、`WasiHttpHooks`、async；是目标态最顺路径。
  - **C API** 支持组件实例化、WIT 值编组、`call_async`、`add_wasip2[_async]`、`add_wasi_http[_async]`、`wasmtime_context_set_wasi_http`；**但没有 `call_concurrent`/`run_concurrent`（issue #13705 仍 open），也没有 `WasiHttpHooks` 公开 C 入口** → C API 只能做 **WASI 0.2 宿主**；P3 async 与 HTTP 策略需 Rust 宿主或 Rust shim。

**评估结论**：方向对，但"最新标准"要落成**可验证的基线**：

- **M0/Phase 1 施工基线：WASI 0.2.12**（`wasi:http/outgoing-handler` + `wasi:io/poll` + `wasi:clocks` + `wasi:random` + `wasi:cli/environment`，可选 `sockets`/`filesystem`）；MoonBit 0.2 可跑，wasmtime C API 可承载。
- **WIT 设计按 0.3 可迁移**：把异步/回调统一成"事件 + 请求 ID"或 `async func` 的 0.3 形态；`wasi:http` 单点封装在 `hn:host/net` 适配层后（M0 可由宿主实现策略，M1 换 wasi:http + hooks）。
- **0.3 的 guest 侧已验证；Phase 0 剩余 spike 是宿主侧**：MoonBit async WIT → 异步组件 → **Rust `run_concurrent` 宿主**（wasmtime 51 或 48.0.11+）→ 真实事件循环/HTTPS/流式 body/取消/背压。若通，P3 可作为 M1 目标；若不通，**不要声称"WASI 0.3 已落地"**，退回 P2 基线。**C API 路径无法驱动 P3**（§3.2 上条）。
- 若"必须 0.3 now"：宿主必须是 Rust（全 Rust 或 C99 + Rust `hnrt` shim），并接受 Phase 0 变长、MoonBit async 工具链风险。

### 3.3 "wasm 容器 hn 应用"与宿主架构

**先拆两层**

1. **引擎容器（先做）**：native 宿主加载一个 MoonBit 引擎组件 + HTML/CSS/资产；应用仍是页面数据，零构建；`.hnapp` 仍是打包单位。这保留当前 "HTML 是应用语言" 的定位。
2. **应用容器（后做）**：`.hnapp` v3 = 组件包（引擎共享或内嵌 + 可选自定义 wasm 组件 + 资源 + manifest/权限/签名）；host 以 WASI 能力 + `hn:host` 接口加载；应用可带 MoonBit/其他语言逻辑；组件可组合第三方件（HTML 解析器、JS 引擎、插件）。

**必须留在 native 的能力**（证据：`platform/hn_platform.h`、`docs/platforms.md`、`rt/hn_http.c`、`rt/hn_sys.c`）

- 开窗/表面/窗口层级/无边框/透明/点击穿透/跨空间/桌宠/几何记忆/屏幕 workarea/backing scale；主循环与生命周期；
- **GPU/Metal 直呈、`hnp_gpu_host` 原语**；软件光栅/文本/图像（现有 `hnsoft`/`hn_cairo`/`hn_gpu` 与 FreeType/CoreText/CG）；
- **系统字体枚举/回退/测量/字形光栅与 CJK**；IME 候选窗/预编辑/提交；
- 音视频解码/输出/AVPlayerLayer/Xv 图层；GIF/PNG 解码（可留 host，也可 later 迁 MoonBit 图像）；
- Cubism Core（闭源二进制 + 授权）、PainterEngine/neb3 等专有/可选后端；
- daemon Unix socket、`posix_spawn`、信号、resident/几何账本；`.hnapp` 打包/签名；
- 系统信息（sysctl/IOKit/proc/statvfs/gethostname）、TLS 根/代理/策略、OS 沙箱与 Wasmtime 自身。

**可以进 wasm 的能力**

- HTML5 + hn 扩展、DOM、CSS 解析/选择器/级联/继承/计算样式、布局（block/flex/inline/absolute/文本换行）、paint → display list、命中/滚动/表单/焦点/IME 预编辑状态、动画时钟、htmx/hx、KV 逻辑、`sys://` 路由与 HTML 片段格式化、内置主题；
- JS 运行时（若采用 wasm 组件）；Canvas2D 账本；Lottie/网格/three 数学与指令生成；Markdown/JSON/CSV 直染；PNG/GIF 解码（可选，若走 wasm 软光栅/CI）。

**宿主实现选项**

| 方案 | 形态 / 改动 | 体积·启动 | 平台 | 兼容 | 维护 | 结论 |
|---|---|---|---|---|---|---|
| **A. C99 宿主 + Wasmtime C API** | 保留 `hnp_*`/daemon/CLI/胶囊；新增 C 侧 WIT 编组、display-list 渲染宿主、全部 host import | 1.6MB → 约 20MB+；JIT；可预编译 cwasm | 沿用现有（Windows 仍缺 `hnp_win32`） | 最高（socket/胶囊/CLI 不动） | 单语言，但手写 variant/list/record 编组繁琐；**无 P3/无 HTTP hooks** | **M0 / 0.2 过渡** |
| **B. 全 Rust 宿主**（wasmtime crate + bindgen!） | 重写窗口/渲染/字体/IME/媒体/daemon（或 FFI 复用 C 平台层） | 20–40MB；可预编译、`run_concurrent` | 三平台可编译，但平台层仍需重写 | 需重写协议/壳，风险高 | 单语言、async/hooks 最顺 | 若愿意重写平台层则最优 |
| **C. C99 宿主 + Rust `hnrt` shim**（wasmtime 51 + WIT bindgen） | Rust 只做 wasm 运行时/策略/类型转换；C 回调提供窗口/渲染/字体/媒体/daemon；display list 以 C ABI 回 C 渲染器 | 同 B；两工具链 | C 层沿用；Rust 静态库跨三平台（未验证 Windows 交叉） | 高（socket/胶囊可不动） | 两语言 + FFI，但边界清晰，P3/hooks 收益确定 | **推荐目标（M1）** |
| **D. wasmoon（MoonBit runtime）** | 直接嵌 MoonBit wasm 运行时 | 小 | JIT 仅 macOS ARM64 / Linux AMD64；**无 Windows**；自述 AI 辅助、未审计、"not for production" | 低 | 早期 | **仅 spike** |
| **E. sidecar 进程** | 常驻 wasm runner 进程 + C 宿主 IPC | 多进程 + 每帧/每输入 IPC | 可三平台 | 协议需重写，延迟/运维复杂 | 复杂 | 不做（除调试） |

**推荐**：**M0 = A（C API + WASI 0.2）** 打通"容器 + display list + 事件 + 截图 + hx/fetch（网络先经 `hn:host/net` 适配层，保留策略）"；**M1 = C（C99 宿主 + Rust `hnrt` shim，wasmtime 51，P3 async + `WasiHttpHooks`）**；若团队接受重写平台层，B 更干净。`wasmoon` 仅 spike；sidecar 排除。

**代价（必须写进产品决策）**

- 当前 `hnapp` 1.56MB / daemon 1.46MB / idle 1.8MB / 秒开；wasmtime 单文件 46MB、C API 制品约 12–15MB（压缩）→ **宿主 20–40MB**（需实测链接后体积）。JIT 启动/内存（解析 spike 含 wasmtime 已见 RSS 24MB）；可 `wasmtime compile` 预编译 cwasm、daemon 常驻、按需实例化来缓解；但**"单文件 1MB 级、秒开"的承诺会破**。
- 每帧 display list 跨 ABI 拷贝、字体 `measure` 跨边界、输入事件、状态同步；需批量/缓存/共享内存优化。**2000 卡 layout 11.7ms + paint 15.5ms 的 16ms 预算本就不宽裕**，wasm 化后必须做增量布局/脏矩形或性能门禁放宽。
- 三平台：新架构 Windows 缺 `hnp_win32`、daemon POSIX-only；Linux 真媒体/GPU 路线图；Rust shim 跨三平台未验证。迁移不能假装对等。

**评估结论**：方向正确；"容器"是 **WASI 组件 + 能力清单**，不是 Docker。宿主不会消失；no-webview 与 native 宿主不矛盾。**先接受体积/启动代价，或明确选择"引擎留 native、wasm 只做扩展/应用容器"的降级目标**（§5.5）。

### 3.4 HTML 超集解析器

**定义（建议写进规格与测试）**

1. **解析层 = WHATWG HTML5**：tokenizer、23 插入模式、错误恢复、2,231 命名实体、foreign content（SVG/MathML）、scripting flag、文档 + fragment 解析、序列化。
2. **扩展层 = hn 语义**：`hn-*` / `hx-*` 属性、`<hn-*>` 自定义元素/直染标签（`hn-md`/`hn-json`/`hn-csv`、`lottie-player`、`hn-three` 等）、`<meta name="hn-*">` 清单、`sys://`、`hn-mesh/live2d` 声明、`js:` 表达式；**不新增 tokenizer 语法**。
3. **扩展注入点**：`<include src>` 从"解析前文本级拼平"改为 **loader 阶段**（在解析前解析 include 树，或解析后替换；避免拼进 `<script>`/属性/上下文敏感位置导致树变化；保留深度/文件数/环检测）；`<link rel=stylesheet>` 由 loader/资产层内联；直染标签在解析后做 DOM 变换（保留原文为源文本）；`hn-*`/`hx-*` 只是属性，由引擎/运行时消费；`sys://` 是 URI 协议，由资源层解析。
4. **边界声明**："HTML 超集"只承诺**解析 + hn 语义**；CSS/布局/JS/DOM API 另有支持矩阵；**不承诺渲染任意网页**（Grid、伪元素、background-image、bidi、表单验证、ARIA、SVG 渲染、WebGL 等均缺，`docs/roadmap.md:42-86`）。若目标其实是"渲染真实网页"，那是浏览器引擎工程，不是本方案，应重新评估 no-webview 约束（§3.7）。

**实现策略**

- **复用 `moonbit-community/html@0.2.5`**：8,221/8,221 html5lib 导入用例（6,636 tokenizer + 1,585 tree）、23 插入模式、2,231 实体、SVG/MathML；本机实测编译到 wasm、仅 import `wasi_snapshot_preview1.fd_write`、`wasmtime run` 正常解析。Apache-2.0。
- 备选/补充 `bobzhang/html_parser@0.2.x`（JustHTML 移植，带 fragment 解析、sanitizer、CSS selector、streaming；JustHTML 声称过 9k+ html5lib/WPT 1,917 treebuilder，移植等价性未证实）；建议 A/B 实测后定，优先前者 + 补 fragment/WPT，或对 fragment 复用后者。
- 已知缺口：`moonbit-community/html` 自述不含 fragment 与非 Data 初始态（解析器初始状态/编码嗅探需补或显式不支持）；无 WPT 级别的完整套件；性能需 profile（下）。
- **与当前 hn 解析器行为差异是迁移风险**：HTML5 会隐式补 `<html>/<head>/<body>`、自动闭合 `<p>/<li>` 等、table foster parenting、属性小写、重复属性取首个、RCDATA/RAWTEXT/script data、模板/foreign content。旧 hn 文档或探针可能依赖宽松行为。建议：
  - 新引擎以 **HTML5 模式为默认**；旧行为如需兼容，设**兼容开关**（`hn-legacy-parse`）或一次性迁移旧文档/探针；
  - 先跑 75 示例 + 探针文档 + html5lib，建立"DOM 规范化等值 / 几何 / runs / display list"差分（§6）；
  - 对 `<include>`/`<link>` 变更做回归（当前 `include_probe` 23 断言）。
- **回退缩路**：自研 WHATWG parser 约 10–15k LOC、2–4 人月（已有 MoonBit 实现 8,221/8,221，重复造轮子无意义）；C/Rust parser（lexbor/html5ever/gumbo）编译 wasm 组件一致性最强，但 MoonBit wasm 不能静态链 C，只能独立组件经 WIT 交换 DOM，引入双内存/编组成本——仅作后备。

**性能事实（Phase 0 必须处理）**

- MoonBit `moonbit-community/html` 在 wasm release + wasmtime 48，未调优：200 卡/62KB 7.1ms、500 卡/155KB 21.4ms、1000 卡/311KB 64ms、**2000 卡/625KB 175ms/次**（RSS 24MB，10/50 次迭代稳定）；同文档 C 子集 parser ≈12ms/次 → **约 14 倍，且随规模超线性**。需 profile（DOM 节点数组/属性 Map/字符串分配/UTF-16 转换）并在 Phase 0 设门禁；2000 卡 196KB 的 C 基线是 parse ~4ms。**不要假设"换包即达标"。**
- HTML5 解析不应在热路径反复全量 parse；热更新/增量更新应走 DOM 增量/片段解析；否则 175ms 级延迟会直接破坏体验。

**CSS 必须同阶段迁移**：HTML 的 DOM 语义变了，若 CSS/级联仍是旧子集，差分无法收敛。`mizchi/css` 可承担标准主体（tokenizer/selector/cascade/computed/style/animation；1,343 测试）；hn 扩展（transition/@keyframes/3D/filter/clip-path/text-shadow/calc/变量/媒体语义）在其上适配，或以 `css_probe` 115 断言 + `layout_probe` 校验。若适配成本过高，按探针移植（2–3 人月）。

**评估结论**：可行，且**不应自研 HTML5/CSS parser**；复用 MoonBit 包 + hn 扩展层 + 一致性/差分测试。**"超集"承诺要谨慎**：解析层可对齐 WHATWG；渲染/JS 层仍是子集；不把"HTML5 解析"当作"网页兼容"。

### 3.5 网络请求与系统信息走 WASI

**事实**

- 本机已验证：MoonBit 组件（wit-bindgen）import `wasi:http/types@0.2.8` + `wasi:http/outgoing-handler@0.2.8`，同步 `fetch-text` 成功访问本机 HTTP（200/404 日志、100KB body、CJK），组件 43KB；P3 `wasi:http/client@0.3.3` 异步组件 180KB 也在 wasmtime 48.0.2 CLI 上成功返回响应。`wasi:sockets` TCP+DNS、`wasi:filesystem` 读亦实测可用（需对应 host flags）。**wasi:http 在 MoonBit 组件链路（P2/P3）可用。**
- wasi:http 的 host 实现决定 TLS/CA/代理/重定向/超时/body 限额；wasmtime 默认实现不跟随重定向、不走代理、600s 超时、内置 webpki-roots；**当前 `hn_http.c` 的 20s 超时、10MB body、5 跳重定向、逐跳白名单、禁降级、系统 CA/代理/证书语义不会自动继承**。
- 当前 `HN_FETCH_ALLOW` 缺省全放行；`hn.fetch` 有 32 并发上限、Promise 由帧循环 drain；`hx-*` 同步请求也在帧循环里触发。
- **异步/UI 阻塞问题**：WASI 0.2 `outgoing-handler.handle` 是同步语义；在单线程引擎里直接调用会阻塞 tick（动画/定时器/后续事件停摆）。WASI 0.3 的 `async func` + `await` 是原生异步；**guest 侧 MoonBit P3 HTTP/async 已实测可用，但宿主嵌入（`run_concurrent`）与完整事件循环未验证**。**M0 必须选一条异步路径**：
  1. 引擎跑独立线程，host 在 UI 线程照常泵事件/呈现上一帧；fetch 阻塞引擎线程（动画暂停）——实现简单但体验一般；
  2. host 异步桥（`hn:host/net`：`fetch-start → id`，响应作为事件/回调送回）——引擎不阻塞；M0 最稳，但严格说不是 guest 直接 wasi:http；
  3. 独立"抓取组件"/worker 用 wasi:http，结果经 host 送回引擎——仍走 wasi:http，复杂度中；
  4. WASI 0.3 async + `run_concurrent`——目标态，Phase 0 宿主侧 spike（需 Rust 宿主/shim）。
  建议：**M0 用 (2) 或 (3) 保证 UI 响应**，把 `wasi:http` 封装在 host 适配层后；**M1 用 (4)**（Rust shim + wasmtime 51）。不要把同步 `wasi:http` 直接裸调进帧循环。
- **系统信息**：WASI 仅 clocks/random/env/fs（无磁盘余量/内存）；CPU load、内存、电池、hostname、OS/arch、uptime、磁盘余量全部自定义 `hn:host/system-info`；`wasi:keyvalue` 是 draft 且 wasmtime 仅 in-memory（不持久），本地 KV 用自定义 `hn:host/kv`。**`sys://` 保留为页面 URI**：store/cpu/memory/disk/uptime/host/battery/info/clipboard/open/notify → 类型化 host 调用；HTML 片段格式化留在引擎（可测试、可确定性）。

**评估结论**：WASI 网络可行，但"WASI 直接对接系统"须准确理解：**WASI 是 host 中介的能力接口，不是直通 OS；策略/系统信息/沙箱都在 host**。建议：HTTP 标准接口 `wasi:http`（M1 起配 hooks 保留策略）；M0 可先经 `hn:host/net` 适配层；自定义 `hn:host/system-info`/`kv`/`clipboard`/`desktop`；默认不授予 sockets/fs；`HN_FETCH_ALLOW` 的既有语义与安全加固一起迁移（§4.6）。

### 3.6 "JS 解析运行时"

**先厘清两种含义与现状**

- **A. 完整 JS 引擎**（执行 `<script>`/`eval`、DOM 桥、事件/定时器/RAF/fetch）——当前已有 QuickJS（可选、Homebrew 依赖、静态库约 1MB、链接进 `hn_rt.c`；`hn.fetch`/DOM/Canvas/媒体/wasm 桥 + 三份 glue）。用户说"引入"更可能是"把 JS 运行时作为正式组件/边界"。
- **B. 轻量 JS 解析/表达式求值**（htmx `js:` 前缀、`hx-vals`、模板表达式）——**`main` 没有 `js:`/`hx-vals`**（当前 htmx 仅 `hx-get/post/target/swap/trigger`）；**`dev` 的 C99 线有 htmx parity：`hx-vals`/`hx-headers` 的 `js:` 前缀在 QuickJS 全局作用域求值**（`dev:rt/hn_rt.c:713`），另有 `hx-select/include/confirm/push-url` 等。若迁移基线包含 dev 非 WebView 特性（§1.3 建议），**表达式求值在范围内**；若只迁 main 语义则不在。两种含义影响的不是"用不用 JS 引擎"，而是"要不要保留/定义受限表达式语义"。
- 现状事实：DOM 桥约 30 个全局函数、全部按 **id 字符串**寻址（`JS_ToCString` → `hn_doc_find_by_id`）；`getBoundingClientRect` 走 JSON 字符串再 parse；Canvas 每个 op 序列化 JSON 调 `hnCanvas2D`；事件/定时器/RAF 由帧循环驱动；`js_scopes` 静态 32 槽**从不释放**；**无内存上限/栈上限/中断超时**；微任务只在帧头处理且回调里的 Promise 顺延一帧；`hn_http.c` 用 **libcurl dlopen + pthread worker**（WASI 不可用）；events/timer 探针实测 72/72、59/59（README 数字过时）；QuickJS 许可实为 **MIT**（README 写 Zlib 有误）。

**候选矩阵（2026-12 证据）**

| 方案 | 成熟度/体积 | 与 wasm 容器/沙箱 | DOM 桥 | 结论 |
|---|---|---|---|---|
| **QuickJS(-ng) 编 wasm，独立组件** | **quickjs-ng v0.18.0**（MIT，活跃，上游 CMake 自带 `QJS_WASI_REACTOR`）：core `ng_Os.wasm` 714KB / `ng_O2.wasm` 1.02MB / cwasm 2.2MB；仅 import wasi_snapshot_preview1（p1）；**fib(30) 65ms、10M loop 176ms，相对原生 1.2–1.4×**；wasmtime RSS 19MB。C→wasi-sdk 的 0.3 支持未 ship（走 P2 或宿主代理） | **JS 在 wasm 沙箱内**；与引擎组件通过 WIT DOM 互调；**跨组件调用实测：u32 ~8.5ns/次、字符串往返 ~127ns/次**（MoonBit↔MoonBit composed；1000 次/帧≈0.13ms，但需按帧批量） | `hn:dom` 接口（资源/ID）；事件/定时器 host 编排；C 侧 WIT 绑定工具链待验证 | **目标态首选**；保留 QuickJS 语义/投入 |
| **QuickJS 留 native host** | 现有 Bellard QuickJS 2026-06-04（MIT）；最成熟；30 桥 + 800 行 glue 可复用；GC/断言坑已踩；native fib30 45ms、loop 151ms、RSS 2.2MB | 绕过 wasm 沙箱（app JS 与引擎/host 同权限）；与"wasm 容器"安全叙事冲突；headless daemon 仍需带 native QuickJS | 每次 DOM 跨 host↔wasm（可批量）；事件 host 编排 | **M0/Phase 1 过渡/兜底**；需如实声明沙箱边界；不作长期目标 |
| **纯 MoonBit `downdiness/js_engine`** | v0.10.1（Apache-2.0，9★，2026-12-15）：tree-walking + 字节码 VM；Test262 strict **98.7% 通过/执行、76.6% 通过/发现**（跳过 10,064）；本机 wasm 构建失败（工具链 `Iter` 构造器）、JS 目标 fib30 8,973ms、wasm 计时返回 0；4,383 单测 | JS 在 wasm 内、无 C 工具链；**与引擎同组件时 DOM 桥零 WIT**；有 `Agent/Realm`、HostHooks、ExecutionPolicy、中断句柄 | 需 DOM API 绑定；能力模型最贴合 | **Phase 3/轻量/表达式候选**；不作首批 `<script>` 替换；同 WIT 门面可换 |
| **Boa（Rust→wasm）** | 0.21.1（MIT）：O3 5.0MB / Os 3.3MB；fib30 1,084ms、loop 2,424ms（**13–16×慢**）；RSS 237MB | wasm 内；组件可行 | WIT；无 DOM/事件循环 | **不选**（慢/大）；离线工具可考虑 |
| **V8 / JavaScriptCore** | 完整、快；体积/构建/平台巨大 | 宿主 native 或大 wasm；JSC 是系统框架 | 需嵌入 | 不在 no-webview/轻量目标内；排除 |
| **Javy / ComponentizeJS** | 把整段 JS 预编译为 wasm 组件（QuickJS/SpiderMonkey 内核；ComponentizeJS ~8MB）；非任意 `<script>` 运行时 | 构建期 | 不适用热脚本/eval | 不做主运行时；可用于应用逻辑组件 |
| **wasmedge-quickjs / quickjs-emscripten** | 前者停更（2024-10）；后者 649KB wasmfile（Node/浏览器宿主，非 WASI 组件） | — | 非 WASI 组件 | 参考；不采用 |

**推荐架构**

- **不重写 JS 引擎；保留 QuickJS-ng**（MIT、活跃、WASI reactor 上游支持）。**JS 放独立 WASI 组件**（目标态），不放引擎核心；短期 native host 过渡/兜底。
- **组件边界**：`engine`（MoonBit）导出 `hn:dom`（v1 沿用 id 字符串 API，后期加 typed/batch）/`hn:canvas`；`quickjs` 组件 import 这些接口，导出 `eval/dispatch-event/invoke-callback/drain-jobs`；`hn.fetch` 走宿主 import（`fetch(method,url,headers,body)->req_id` + 完成回调）——**不链接 `quickjs-libc`**，不给文件/进程/网络直通；WASI 0.3 `async`/`future` 作为后续替换，不作首期依赖。
- **事件循环**：宿主 `hn_rt_frame` 仍是唯一调度者。每帧：推进虚拟钟 → 到期定时器/RAF → **每个任务后 drain 微任务**（修掉现状"回调里的 Promise 顺延一帧"）→ HTTP 完成回调 → 动画/轮询 → 帧尾一次渲染。JS 组件不内部跑钟；`setTimeout` 注册为宿主句柄+到期时间；监听器/定时器存**整数句柄**，**不跨 WIT 传函数指针**；`preventDefault`/`stopPropagation` 作为返回值回传。热重载/销毁时回收句柄（现状 `js_scopes` 永不释放是泄漏，别继承）。
- **DOM 桥两档**：v1 复用现有 30 桥 + 800 行 glue（改 WIT import；`getBoundingClientRect` 改 typed record 去掉 JSON 字符串）；v2 按帧批量（DOM/style/canvas ops 一次 `apply-ops`；Canvas 已是 JSON/op，帧级 batch 收益最大；大块像素/图片一次拷贝，不共享内存）。
- **native host 过渡**：引擎保持**被动**（host 编排：输入 → engine 命中/状态更新 → 返回需派发的 JS 事件/求值任务 → host 跑 QuickJS → JS 调 engine DOM 导出 → 再 tick），避免"engine → host → JS → engine"重入。M0/Phase 1 用 native QuickJS（复用现有桥/GC 规避），Phase 2 切 wasm 组件并退役 native 路径；两者共用同一 WIT/语义门面，不设两套语义。
- **为什么 JS 不长期留 host**：每次 JS→DOM 走 host↔wasm 延迟更高、要维护两侧 ABI；无法交付 wasm 沙箱；headless daemon 仍得带 native QuickJS。仅当 wasm QuickJS 在真实 DOM 负载上显著不达标时作桌面兜底（**当前未测该场景，属未决**）。
- **为什么暂不用 `js_engine`**：架构最贴合（同组件零 WIT、有中断/预算），但兼容/性能/构建暂不达首批替换线；Phase 3 做 A/B（同 WIT 门面），轻量模式（无 `<script>`/仅表达式）可先行评估。
- **"解析运行时" B（表达式）**：若 dev 基线保留 `hx-vals/hx-headers js:`，**先沿用 QuickJS 求值语义**保兼容；若未来要对齐 htmx 2.x `hx-on`/`hx-vals js:` 或做受限表达式，定义标识符/字面量/算术/比较/成员/函数白名单 + 步数/时间预算、禁 `eval`/`Function`/循环；不要为此引入 Boa/V8，也不要造成"两套 JS 语义"。
- **安全/限额**：组件里用 quickjs-ng 的 interrupt handler + `JS_SetMemoryLimit`/`JS_SetMaxStackSize`；宿主侧脚本 eval 超时/内存/栈上限；per-app JS 能力=WIT 显式接口；JS 在 wasm 内才继承 WASI 沙箱；JS 留 host 时明确"应用 JS 与引擎同权限"。
- **许可**：QuickJS Bellard/quickjs-ng 均 MIT（README 的 Zlib 描述应改）；js_engine Apache-2.0；Boa MIT；Javy Apache-2.0；ComponentizeJS Apache-2.0；纳管前核。
- **工作量**：P0 契约+验证 1–2 人周；P1 主体迁移 3–5 人周；P2 收口（batch/限额/异步/退役 native）2–3 人周；核心 **6–10 人周**，可选 js_engine/表达式 A/B 另 2–3 周。C 侧 WIT 绑定工具链（wit-bindgen C / Rust 包装 / componentize-qjs）是主要未验证项。

**评估结论**：主题不是"写 JS 引擎"，而是"**JS 运行时放哪一层、如何跨边界、如何与事件循环/沙箱对齐**"。实测支持：**保留 QuickJS、独立 WASI 组件为目标、native host 为过渡、js_engine 为后手**；跨组件调用成本可控但必须按帧批量。**不重写完整 ES 引擎**；当前 `main` 无 `js:`，`dev` 基线的 `hx-vals js:` 需保留表达式求值语义。

### 3.7 "核心仍然是 no-webview"

**如何守住**

- 宿主不引入 WKWebView/WebView2/WebKitGTK/Chromium/Servo/CEF；渲染仍走自研 display list + native 光栅/GPU；HTML/CSS/JS 复用库不构成 WebView。
- 迁移方案中把"no-webview"写成 ADR 与 CI 约束：依赖审计禁止浏览器引擎；`hnapp` 产物不链接 WebKit 等；发现 WebView 依赖即失败。
- 明确 no-webview 的**边界**：它禁止"用系统/内嵌浏览器渲染"，不禁止"实现 HTML5 解析/CSS/JS"；也不等于"不需要 native 宿主"。

**需要用户确认的范围风险**：如果"HTML 超集 + JS 运行时"的真实目标是**渲染任意网页/贴近浏览器兼容**，那就不是"迁移"，而是"造浏览器引擎"——HTML5 解析只是 10% 的工作，CSS 布局（Grid/表格/浮动/bidi/字体）、DOM/Web API、JS 兼容、安全沙箱、性能都是年级工程；届时 no-webview 的成本远高于 WebView 试验。**建议坚持 hn 定位**：HTML5 解析 + hn 扩展 + 子集 CSS/JS，服务 agent 生成 UI/桌面轻应用，而不是网页兼容。若用户改主意要网页兼容，应回到"WebView 做画板 + 我们做容器/窗口/agent 面"的 pivot，而不是 MoonBit 重写。

---

## 4. 目标架构（推荐方案）

### 4.1 分层

```
┌─────────────────────────────────────────────────────────────────────────────┐
│ 原生宿主（C99 平台层 + Wasmtime；M1 可换成 C99 + Rust hnrt shim / 全 Rust）       │
│  daemon（Unix socket JSON-lines，兼容 hn CLI） / 窗口壳 / 生命周期 / 胶囊/签名     │
│  ┌───────────────────────────┐   ┌────────────────────────────────────────┐  │
│  │ 渲染宿主：display list →    │   │ 能力宿主：window/input/IME/font/        │  │
│  │ hnsoft / hn_cairo / hn_gpu  │   │ media/system-info/kv/clipboard/desktop │  │
│  │  + FreeType/CoreText + 视频 │   │  /assets/policy/TLS/HTTP               │  │
│  └───────────────────────────┘   └────────────────────────────────────────┘  │
│  Wasmtime（WASI 0.2 → 0.3；组件实例化/能力挂载/资源限额/CVE 更新）              │
└───────────────▲───────────────────────────────────────────────▲─────────────┘
                │ WIT：wasi:http/clocks/random/env (+可选 sockets/fs)  │
                │ WIT：hn:host/{window,render,input,font,media,...}    │
                │ WIT：hn:engine（tick/事件/render/control）            │
┌───────────────┴───────────────────────────────────────────────┴─────────────┐
│ 引擎组件（MoonBit → wasm32-wasi component，单实例/应用）                      │
│  HTML5+hn loader → DOM → CSS/cascade → layout → paint/display list → anim     │
│  context（命中/滚动/表单/焦点/IME 预编辑） · htmx/hx · 定时器/RAF · KV 逻辑  │
│  sys:// 路由/片段 · 主题 · Canvas 账本 · Lottie/three/mesh 数学（Phase 3）      │
└─────────────────────────────────────────────────────────────────────────────┘
                │ 可选：hn:dom（engine 导出，JS 组件导入）
┌───────────────┴─────────────────────────────────────────────────────────────┐
│ JS 组件（Phase 2/3：QuickJS-ng wasm 或 纯 MoonBit js_engine；M0：host QuickJS）│
└─────────────────────────────────────────────────────────────────────────────┘
```

**所有权矩阵**

| 能力 | 归属 | 接口 | 备注 |
|---|---|---|---|
| 窗口/表面/几何/光标/层级/透明/点击穿透 | host | `hn:host/window` | 保留 `hnp_*` 实现 |
| 渲染/GPU/视频图层/截图 | host | `hn:host/render` | display list 一帧一批；视频走 layer handle |
| 字体度量/字形/系统字体/CJK | host | `hn:host/font` | 测/画同源；引擎缓存 measure |
| 输入/IME/剪贴板/焦点/缩放 | host → engine | `hn:host/input` + engine 导出 | 事件队列；不在 host import 中重入 guest |
| HTML5+hn 扩展/DOM/CSS/布局/paint | engine | 内部 | MoonBit；C 引擎为 oracle |
| 命中/滚动/表单/焦点/动画/htmx | engine | 内部 | 复用现有语义/探针 |
| 网络 HTTP | host（策略）+ guest（wasi:http） | `wasi:http`（M1/hooks）；M0 `hn:host/net` 适配 | 保留 allowlist/redirect/降级/超时/限额/CA/代理 |
| 系统信息 | host | `hn:host/system-info` | CPU/内存/磁盘/uptime/host/battery |
| KV/剪贴板/通知/open-url | host | `hn:host/kv`、`clipboard`、`desktop` | 权限清单；`sys://` 映射 |
| 媒体解码/播放/图层 | host | `hn:host/media` | 状态机可留 engine；AVFoundation/Xv |
| 资产（图片/字体/JSON/CSS/include） | host | `hn:host/assets` | 只读 app 根/胶囊；不 preopen `$HOME` |
| wasm 纯计算模块 | host | `hn:host/wasm` | 替代 wasm3；fuel/内存限额；不授予 WASI |
| JS | host（M0）→ JS component（Phase 2） | `hn:script` / `hn:dom` | 见 §3.6 |
| agent 控制面 | host ↔ engine | control 队列 | 保留 CLI/socket op；window 应用可统一 |
| 胶囊/签名/权限 | host | manifest v3 | 见 §4.6 |

### 4.2 WIT 草案（示意，非最终）

> 目标：wasi:http@0.2.12 施工；语义按 0.3 可迁移。世界名与包名待定（`hn:host@0.1.0` / `hn:engine@0.1.0`）。

```wit
package hn:host@0.1.0;

interface types {
  type color = u32;
  type error = string;
  type image-id = u32;
  type media-id = u32;
  enum font-family { system, monospace, serif }
  enum window-level { normal, floating, desktop }
  enum cursor { default, pointer, text }
  enum pointer-button { left, middle, right }
  enum key { escape, return, tab, backspace, delete, left, right, up, down,
             home, end, page-up, page-down, f1, f2, f3, f4, f5, f6, f7, f8,
             f9, f10, f11, f12, printable, space, insert }
  record rect { x: f32, y: f32, w: f32, h: f32 }
  record size { w: u32, h: u32 }
  record font-desc { size-px: f32, weight: u16, italic: bool,
                     letter-spacing: f32, family: font-family }
  record font-metrics { ascent: f32, descent: f32, leading: f32 }
  record bitmap-frame { pixels: list<u8>, width: u32, height: u32 }
  enum media-state { idle, loading, ready, playing, paused, ended }
  variant input-event {
    resize(size),
    pointer-move(x: f32, y: f32),
    pointer-down(x: f32, y: f32, button: pointer-button),
    pointer-up(x: f32, y: f32, button: pointer-button),
    scroll(dx: f32, dy: f32, x: f32, y: f32),
    key-down(key: key, text: option<string>, mods: u32),
    key-up(key: key, mods: u32),
    ime-preedit(text: string, cursor: u32),
    ime-commit(text: string),
    focus-in, focus-out, scale-changed(scale: f32), screen-changed,
  }
  variant control-request {
    dom(max-depth: u32), text(element: option<string>), dump,
    eval(source: string), shot(path: option<string>),
    event(kind: string, target: option<string>, x: option<f32>, y: option<f32>),
    ping,
  }
  variant control-response {
    dom(string), text(option<string>), dump(u32), eval(string), ok,
    link(option<string>), error(string),
  }
}

interface window { /* create/set-title/resize/move/set-click-through/origin/scale/close；desc 含透明/无边框/层级/跨空间/几何 */ }
interface render { /* 14 类 command（rect/text/image/clip/quad/polygon/mesh/bitmap/clear/pdata/pattern/clip-path/tris）+ video-layer；帧级 present */ }
interface input  { /* host → engine：事件队列；或 engine 导出 next-event/tick */ }
interface font   { /* measure/metrics（+可选 rasterize-glyph） */ }
interface assets { /* read/load-image/image-size/release */ }
interface system-info { /* host/cpu-load/memory/disk-free-gb/battery */ }
interface kv     { /* get/set/delete */ }
interface clipboard { /* get-text/set-text */ }
interface desktop   { /* notify/open-url */ }
interface media     { /* open/close/play/pause/seek/volume/muted/loop/duration/position/state/attach-layer/read-frame */ }
interface wasm      { /* load pure core module / call；限额 */ }
interface net       { /* M0 适配：fetch-start/fetch-cancel；或封装 wasi:http（M1 用标准） */ }

world hn-app {
  // WASI 标准（0.2.12；0.3 目标名见 wasi.dev）
  import wasi:cli/environment@0.2.12;
  import wasi:clocks/wall-clock@0.2.12;
  import wasi:clocks/monotonic-clock@0.2.12;
  import wasi:random/random@0.2.12;
  import wasi:http/types@0.2.12;
  import wasi:http/outgoing-handler@0.2.12;
  import wasi:io/poll@0.2.12;
  // 可选、默认不授予：
  // import wasi:sockets/types@0.2.12; import wasi:sockets/ip-name-lookup@0.2.12;
  // import wasi:filesystem/types@0.2.12; import wasi:filesystem/preopens@0.2.12;
  // 自定义 host 能力（按权限清单挂载）
  import hn:host/window@0.1.0;
  import hn:host/render@0.1.0;
  import hn:host/input@0.1.0;
  import hn:host/font@0.1.0;
  import hn:host/assets@0.1.0;
  import hn:host/system-info@0.1.0;
  import hn:host/kv@0.1.0;
  import hn:host/clipboard@0.1.0;
  import hn:host/desktop@0.1.0;
  import hn:host/media@0.1.0;
  import hn:host/wasm@0.1.0;
  // M0（C API 无 wasi:http hooks 时）可加：
  // import hn:host/net@0.1.0;   // fetch-start/cancel；策略在 host
}
```

**引擎导出（示意）**：`hn:engine/app` 暴露 `init(config)`、`handle-event(ev)`、`tick(now-ms)`、`render()`、`control(req)`、`shutdown`；0.3 目标态改为 `run: async func(config) -> result` + `input.next-event().await` + `render.present(...)`。

**display list 过边界的设计要点**

- 当前 `hn_cmd` 含 `const char *text`、`const float *poly`、`const hn_grad_stop *gstops`、`mesh_verts`、`bitmap`、`clip_segs`、`font` 等指针（`hn.h:111-186`）；**不能直接跨 wasm 传结构体**。
- 方案：每帧**一次批量**提交——把 14 类命令序列化为紧凑、自包含的帧缓冲（字符串/数组内联偏移，或 WIT `list<command>` + 扁平 `list<u8>`/`list<f32>`）；图片/视频/字体以 **host 分配的 `image-id`/`media-id`** 引用（像素/字形不进 wasm，`bitmap`/`pdata` 仅 canvas/离屏需要时传像素块或共享内存）；`render.present(frame)` 一次调用；禁止逐指令 WIT 调用。
- `image` 解码、字体加载、视频帧留在 host；`canvas` 的 `bitmap`/`pdata` 若走 host 光栅，可传像素缓冲（或后续共享内存零拷贝）；`Frame` 带 width/height/scale/background/version，便于缓存与兼容。
- 先在 Phase 0 做 **display list 抽离 + 像素对账**：把现有 `hnsoft`/`hn_gpu` 抽成 host 渲染库，用现有探针页经"外部 display list 文件/共享内存"出 PNG，与现引擎逐像素/逐指令比对。注意：**当前光栅在引擎内**（`hnsoft`/`hn_cairo` 编进 app，仅 GPU 走 `hnp_gpu_host`），"display list 交宿主"不是现成事实，需要抽取。

### 4.3 事件循环与线程模型

**M0（WASI 0.2 / 同步 tick）**

- **UI 线程**：`hnp_pump` 排干事件 → 转 `hn:host` 输入/控制队列；按当前 16ms/N/-1→250ms 节拍维护帧钟；收到 `render` 帧后由宿主光栅/GPU 上屏；宿主处理窗口/IME/媒体/截图。
- **引擎线程**：wasm 实例独占；宿主通过 `handle-event`/`tick`/`render`/`control` 串行调用；engine 返回"下一拍时间 + 是否脏"；**host import 回调里绝不同步重入 guest 导出**。
- **网络异步（M0）**：host `hn:host/net` 发起异步请求（复用 `hn_http.c` 策略/线程），响应作为事件注入下一拍；引擎不阻塞。**不要把同步 `wasi:http` 直接放帧循环**；若必须用 wasi:http，采用独立抓取线程/组件（见 §3.5）。
- **agent 控制面**：把 `open/update/close/list/dump/text/event/shot/eval/dom/persist/restore/resident` 映射为 host 控制队列项，在引擎空闲拍处理；`shot` 由宿主渲染器从最后一帧/强制重绘出 PNG；结果回 socket 响应。这样 **window 应用也可支持 `eval/shot/text/event`**（当前 `hn_daemon.c:843-855` 明确不支持），对 agent 闭环是增益；协议保持向后兼容。
- **JS（M0 host → Phase 2 wasm 组件）**：宿主编排：输入 → engine 命中/状态更新 → 返回"需派发的 JS 任务/目标"→ host/JS 组件跑 QuickJS → JS 调 engine DOM 导出 → 下一拍 tick；避免重入。定时器/RAF 由宿主帧钟驱动；**每个任务后 drain 微任务**（修掉现状顺延一帧）；监听器/定时器存整数句柄，不跨 WIT 传函数指针；DOM 桥 v1 复用 id 字符串 + 按帧 batch。

**M1（WASI 0.3 / async）**

- 引擎组件导出 `run: async func`；宿主用 `run_concurrent` 启动；guest 循环 `input.next-event(timeout).await` → 处理输入/控制/`tick` → `wasi:http.client.send(...).await` → `render.present(surface, frame)`（可合并/背压）；host 在 UI 线程渲染上屏。引擎线程 + UI 线程通过 channel 通信；P3 的 async 唤醒可跨组件/宿主传播，解决"同步 HTTP 阻塞帧"。
- 若 P3 不通：退回 M0 模型；0.3 目标暂缓，WIT 保持可迁移。

**控制/生命周期**

- `open` → 创建 wasm 实例/挂载能力（按 `hnapp` manifest）；`update` → 新文档/热更新（增量或重载）；`close` → 销毁实例；`resident` → 宿主登记并在 daemon 启动时重建；`persist/restore` → `.hnapp` v3（§4.6）；多窗口/一窗一进程仍是宿主选择（当前每窗一进程；M1 可统一为宿主实例，改善 window 控制面）。

### 4.4 渲染、文本与富媒体

- **推荐：语义核心 wasm + host 光栅/GPU/文本服务/媒体/IME**（混合 c）。理由：保 16ms/内存/GPU 直呈/视频图层/系统字体/CJK/IME/截图；display list 是现成接缝；MoonBit 不必重写光栅/字体。
- **备选 b（光栅/文本进 wasm）**：仅作可选 headless/CI/确定性路径（`tiny-skia-moon`/`mizchi/font`，或 C 光栅→wasm 独立组件）；不作为主路径——CJK 字体 10–20MB 进内存、FreeType 不能链、GPU/视频仍需 host、质量/回归成本大。
- **文本/字体**：第一阶段 **host 服务**（measure/metrics/raster）——保持"测量与光栅同源"（ADR-001 的教训）；引擎侧缓存 measure；字体枚举/回退/授权在 host；IME 留 host，预编辑状态可在 engine。第二阶段评估 `mizchi/font`/HarfBuzz wasm shaping/bidi（复杂脚本/确定性），但需先定义跨平台确定性口径（当前仅 `HN_NO_TEXT` 跨架构成立）。
- **富媒体矩阵**：
  - Canvas2D：账本/op 录制留 engine（复用 `hn_canvas.c` 思路 + JS glue）；光栅 host。
  - Lottie（2,216）、three 子集（1,420，非 WebGL）、mesh（419）：纯数学/指令生成，Phase 3 可迁 wasm；复用现有探针。
  - GIF/PNG（567/471）：host 或迁 `mizchi/image`；保持像素一致。
  - 视频/音频：host（AVFoundation/Xv）；状态机可留 engine；`hnMedia*`/`hnWasm*` 桥语义保留（wasm3 换成 `hn:host/wasm`）。
  - Cubism `.moc3`：闭源 Core + 授权；**留 native 或裁剪**，不进 wasm（授权/二进制/体积）。
  - PainterEngine/neb3/CG/ity 等可选后端：留 native 或裁剪。
  - no-webview：继续自研 display list/布局/绘制 + native host；不嵌 WebView/Chromium；复用解析器/字体/JS 库不等于 WebView。
- **headless/CI**：宿主渲染器出 PNG；确定性依赖固定字体/时钟/种子/`-ffp-contract=off`（若光栅仍 host，跨平台像素一致需固定字体/光栅版本；布局确定性可保留）；补 golden PNG/VRT 基线（当前缺）。

### 4.5 网络、系统与 `sys://`

- **HTTP**：`wasi:http`（M1 起用 wasmtime `WasiHttpHooks` 实现白名单/重定向/降级/超时/限额/代理/CA；M0 用 `hn:host/net` 适配层复用 `hn_http.c`）。保底语义：20s 超时、10MB body、5 跳、逐跳 allowlist、禁 HTTPS→HTTP、32 并发（可调）、`HN_FETCH_ALLOW` 环境变量兼容 + 新 manifest 权限；补私网/SSRF/DNS rebinding/重定向策略（在 host）。
- **协议/能力**：默认不授予 `wasi:sockets`（裸 TCP/UDP）；HTTP 只允许 manifest 中 `net.hosts`；`sys://open` 仅白名单 scheme；文件系统只读 preopen app 根/胶囊（绝不 `$HOME`）；`wasi:filesystem` 路径穿越/symlink 防护（wasmtime ≥48.0.11 修 Windows fs 逃逸）。
- **系统信息**：`hn:host/system-info` 类型化值；`sys://` 路由保留（store/cpu/memory/disk/uptime/host/battery/info/clipboard/open/notify），HTML 片段格式化在 engine（探针可断言）；`sys://clipboard`/`notify`/`open` 走权限与用户手势策略。
- **KV**：`hn:host/kv`（per-app 命名空间、原子写、限额）；`wasi:keyvalue` draft/不持久，不用。
- **`hn.fetch`/htmx**：engine 发起请求（异步），host 执行 wasi:http/适配层；响应事件回 engine；`js:` 表达式/JS 运行时经 host 编排；`hx-*` 语义保留现有 htmx parity（`hx-get/post/put/delete/patch`、`hx-select/include/vals/headers/confirm/push-url`、`swap`、`every` 等）。

### 4.6 能力、沙箱与胶囊

**现状**：无显式沙箱；`HN_FETCH_ALLOW` 缺省放行；`.hnapp` 未签名、restore 执行脚本；daemon socket 无鉴权；`sys://` 宽面（§2.3C）。

**迁移后模型**（WASI no-ambient-authority 只是底座，自定义 import 才是主能力面）：

- **权限清单**（`.hnapp` v3）：`net.hosts`（含重定向/子域/禁私网/DNS）、`system`（cpu/memory/disk/uptime/host/battery 逐项）、`clipboard`（read/write）、`desktop`（notify/open-url）、`media`（路径/URL）、`assets`（根）、`kv`、`wasm`（纯计算/限额）、`script`（eval 策略）。**默认拒绝**；未授权接口不写入 linker；动态点（host/path/URL）二次校验。
- **组件挂载**：host 按 manifest 只链接已授权 WIT import；网络/系统/剪贴板/通知/文件各自独立接口；`sys://` 拆成类型化能力，不再整包开放。
- **签名与完整性**：`.hnapp` v3 = manifest（权限/入口/资源/版本/引擎版本/能力签名）+ 组件 + 资源 + Ed25519 签名；host 校验后才 restore；v1 未签名只在显式 dev 模式接受；修 `persist` 漏 CSS、restore 硬编码 480×700 等旧账。
- **daemon socket**：目录 0700 + socket 0600 + 同 uid 校验（SO_PEERCRED/getpeereid）+ 可选 token；`eval/open` 等审计。
- **wasm/JS 沙箱**：JS 在 wasm 内则继承同一 WASI 能力；JS 留 host 则明确"与引擎同权限"（不推荐作为最终态）；嵌套 wasm 不授予 WASI，限 fuel/内存/模块大小；媒体解码器仍是 native 攻击面。
- **资源限额**：`max-resources`、内存/表/栈上限、display list/帧大小、HTTP body/header、KV/存储、Wasm 模块数与 fuel、防递归/深 HTML/实体爆炸；拒绝服务测试纳入 CI。
- **CVE 节奏**：wasmtime 48.0.11+/51.0.1+；跟踪 48 LTS；WASI HTTP p3/hook 相关安全公告；`wasmtime` 版本写入发布清单与 SBOM。
- **agent 兼容**：保留 `~/.html-native/hn-daemon.sock`、JSON-lines、`hn` CLI 与 op 集/响应字段；`open/update/close/list/dump/text/event/shot/eval/dom/persist/restore/resident` 语义不变；新增能力（window 应用控制、`hn inspect`）只增不改；v1 胶囊读取兼容。

---

## 5. 迁移策略与阶段计划

### 5.1 原则

1. **绞杀者，不做一次性重写**：C 引擎冻结为 oracle/回退；新引擎按能力逐阶段替换；`HN_ENGINE=c|mbt` 双栈开关；每阶段可验证、可回退。
2. **垂直切片先行**：Phase 0 用 2–3 个真实 example 打通"HTML5 → CSS → 布局 → display list → 现有光栅 → PNG/窗口"，而不是先写 2 万行。
3. **差分是生命线**：以 `hncore parse/boxes/text/paint/render`（升级为稳定 JSON/二进制）为 oracle；DOM 规范化等值、盒几何容差、text runs、display list 逐指令、PNG 像素 diff；复用 37 族探针改双跑；补 golden PNG/VRT（当前缺）。
4. **标准/生态优先，语义自研**：HTML5/CSS/字体/JS 尽量复用；hn 的 inline/CJK/display list/context/动画/hn 扩展自己写。
5. **性能门禁前置**：2000 卡 parse/layout/paint、启动、内存、二进制体积、帧时间写入 Phase 0 exit criteria；不达标不进入下一阶段。
6. **范围冻结**：不把"网页兼容"混进来；新 hn 能力先问是否服务于 agent UI 定位（README 的子集冻结纪律延续）。

### 5.2 Phase 0（3–5 周）：spike 与拍板

| # | Spike | 验证内容 | 产出/决策 |
|---|---|---|---|
| S1 | **MoonBit 组件 + 宿主垂直切片** | MoonBit 组件导出 `app`，import 自定义 WIT；宿主（C API）开窗/收事件/收 display list 帧；现有光栅出 PNG 与现引擎对账 | 宿主方案 A 可行性；WIT/display list 编组成本；窗口垂直切片 |
| S2 | **HTML5 + CSS + 布局 + paint 切片** | `moonbit-community/html` + `mizchi/css` + 自研布局/paint；2–3 个 example（agent-card/dashboard/inputs）跑通；2000 卡 parse/layout/paint 微基准 | 性能门（如 ≤1.3× C 或增量布局计划）；HTML5 行为差异清单；CSS 适配范围 |
| S3 | **WASI 网络/系统 + 策略 + 0.3 async** | **已预研**：0.2 wasi:http 组件 43KB、P3 HTTP 客户端 180KB、P3 async export 37KB、sockets TCP+DNS/fs 读均实测（wasmtime 48 CLI）；**待做**：重定向/白名单/超时/限额策略、`hn:host/system-info`、Rust `run_concurrent` 宿主 + 事件循环 + HTTPS/流式/取消 | 0.2 基线确认；0.3 宿主侧可行性与 M0/M1 异步路径（host net / 抓取组件 / P3） |
| S4 | **JS 方案** | **已预研**：quickjs-ng 0.18 → wasm 1.0MB/714KB、1.2–1.4× native；跨组件 u32 8.5ns/字符串 127ns；js_engine 本机 wasm 构建失败/性能不足；Boa 13–16× 慢。**待做**：quickjs-ng reactor + WIT 桥 + 真实 DOM 负载帧耗时；C 侧 WIT 绑定工具链；native host A/B | JS 放置；沙箱边界；M0/Phase 2 路线；基准数字 |
| S5 | **宿主/体积/启动** | wasmtime 48.0.11/51 链接后二进制、冷启动、内存、cwasm 预编译；C99 宿主+C API vs C99+Rust shim；Mac/Linux 构建 | 体积/启动预算；宿主选型；是否降级目标（§5.5） |
| S6 | **差分/基线补课** | `hncore` 稳定输出格式；golden PNG/VRT；75 examples/探针文档清单；HTML5 差异样本 | 对等测试框架；差异基线 |

**出口条件（go/no-go）**：S1/S2 垂直切片可复现；2000 卡性能在门内或有可行优化路径；S3 明确 0.2/0.3 与异步路径；S4 明确 JS 放置；S5 体积/启动在用户预算内；WIT/宿主选型拍板。**任一关键项不达标，走 §5.5 回退/降级，不硬推。**（S3/S4 的 guest 侧已部分完成，降低 Phase 0 风险，但 **S1/S2/S5 仍是最大未知**。）

### 5.3 Phase 1–3

> 阶段可按能力重叠/并行（例如 WASI/JS 与布局/paint 并行），下表为顺序关键路径的粗估；总工期以 §5.4 与 Phase 0 校准为准。

**Phase 1（10–16 周）：语义核心 MVP（macOS-first）**

- 交付：HTML5 + hn loader/扩展层；DOM（索引/arena；UTF-16/UTF-8 索引统一）；CSS（复用 `mizchi/css` 主体 + hn 扩展）；布局（block/flex/inline/文本换行/absolute；C 语义重写）；paint → display list；context（命中/滚动/表单/焦点/基础输入）；htmx/hx（load/click/every/表单/swap/select/include/vals/headers/confirm/push-url）；headless `hn open/shot/dump/text/event` 经 daemon；`HN_ENGINE=mbt` 开关；C 引擎冻结新特性。
- 验证：75 examples + 探针文档双跑差分；HTML5 html5lib/WPT 导入；CSS 测试；性能门；agent 协议回归。
- 不做：动画/过渡（可后置到 P2）、JS、网络、富媒体、IME（先基础输入）。

**Phase 2（10–16 周）：运行时、WASI、JS、能力、组件化宿主**

- 交付：动画/过渡/@keyframes/Lottie 时钟；表单/选择/IME 桥；**JS：Phase 1 已 native host QuickJS（被动引擎/宿主编排），本阶段切 QuickJS-ng WASI 组件（`hn:dom`/`hn:canvas` WIT + 帧级 batch + 宿主请求 ID fetch + 句柄/微任务修正 + 内存/栈/中断限额）并退役 native 路径**；DOM/Canvas/媒体桥 + 定时器/RAF；WASI HTTP + 系统信息/KV/剪贴板/通知/open；`sys://` 映射；权限清单/签名胶囊；`.hnapp` v3；M1 宿主（Rust shim + wasmtime 51 + P3 async + hooks，或按 S5 决定）；window 应用统一控制面；性能优化（增量布局/脏矩形如需要）。
- 验证：网络策略/安全测试；agent CLI 全 op；胶囊 v1/v2/v3；JS 兼容/性能；窗口 `shot/text/event/eval`；macOS 灰度默认 + 回退。

**Phase 3（12–20 周）：富媒体、平台、切换**

- 交付：Canvas/Lottie/three/mesh/MD/JSON/CSV；可选 wasm 软光栅（headless/CI）；Linux/Windows 宿主；WASI 0.3（若 S3 通过）；增量布局/脏矩形；golden/VRT；性能/内存收口；默认引擎切 MoonBit；C 引擎保留至少一个 release 作 fallback/oracle；删除 WebView 试验与旧壳；文档/迁移指南。
- 验证：全量探针/示例/跨架构确定性；平台对等矩阵；发布验收；sunset C。

**Phase 4（持续）：生态**

- 应用容器（`.hnapp` v3 组件包）、WIT SDK/CLI、第三方组件（解析器/CSS/JS/字体/媒体）、组件市场/签名、多语言示例；MoonBit 包贡献上游（HTML5 fragment/性能、CSS、js_engine）。

### 5.4 工作量与角色

> 粗估，±50%；以 1–2 工程师 + AI 为主；含测试/差分/文档；不含"网页兼容"。各工作包为独立估计、含重叠（差分/性能贯穿各阶段），**不做简单相加**；总估算按阶段汇总，Phase 0 后校准。

| 工作包 | 人月 |
|---|---|
| HTML5 复用+扩展+loader、CSS 复用+适配、探针对齐 | 2–4 |
| 布局 + paint/context/命中/滚动/表单/事件 | 6–10 |
| 动画/过渡/IME/桥 | 2–4 |
| runtime/JS/WASI/WIT/宿主适配/胶囊/安全 | 4–7 |
| Canvas/Lottie/three/mesh/MD/fmt | 4–7 |
| 富媒体/Cubism/平台（Linux/Windows） | 4–8 |
| 差分/性能/golden/发布 | 3–5 |
| **Phase 1 语义核心 MVP**（parser/DOM/CSS/layout/paint/context/htmx，无 JS/WASI/富媒体） | **6–10 人月（4–6 个月）** |
| **核心 macOS 对等**（P1+P2，含 JS/WASI/宿主/胶囊/安全，不含富媒体/Windows） | **10–16 人月（6–10 个月）** |
| **全量**（+CS/富媒体/Linux/Windows） | **20–32 人月（12–20 个月+）** |
| 只迁语义核心、runtime/平台留 native | 约 6–9 个月 |

瓶颈不在"写代码"：差分/性能/平台调试/IME/CJK/JS 兼容是主要成本（AI 可压缩编码但不压缩验证）。

### 5.5 备选/回退路线（建议 Phase 0 同时评估）

| 路线 | 做法 | 周期 | 适用 |
|---|---|---|---|
| **B1. 容器优先（C→wasm）** | 现有 C99 引擎（含 FreeType/QuickJS）用 wasi-sdk 编 wasm32-wasip1 + 组件，宿主 WIT 提供窗口/文本/媒体/GPU；验证容器/沙箱/display list/宿主链路；复用 37 族探针 | 1–2 个月 | 真实目标是 **wasm 容器/沙箱/标准接口**，而非"必须 MoonBit"；可作为 host/WIT 的先行 spike；之后再逐模块用 MoonBit 替换 |
| **B2. 合规优先（不迁语言）** | 保留 C99 引擎，替换 HTML/CSS 为 lexbor/html5ever + html5lib/WPT CI；修 QuickJS vendoring/安全/胶囊 | 1–2 个月（parser/CSS） | 痛点只是 HTML5 合规/子集缺陷；成本最低 |
| **B3. MoonBit native 先行** | MoonBit 编 native 静态库（`extern "C"`/`#export_name`/`moonbit_init`）接入 C 宿主，先做差分/替换纯模块（parser/css/js_engine），再切 wasm 组件 | 2–4 个月 | 想先验证 MoonBit 代码质量/性能，暂不承担 wasm 宿主成本；但目标态仍需 wasm 容器 |
| **B4. 全 Rust 引擎** | Rust + wasmtime + quickjs/boa + html5ever + 自研布局 | 6–12 个月 | 若"生态"优先于 MoonBit 战略；不推荐在已定 MoonBit 前提下摇摆 |
| **B5. 引擎留 native + wasm 做应用/插件** | C99 引擎继续；wasm 容器只承载用户应用逻辑/插件/网络隔离 | 1–3 个月 | 若"单文件 1.6MB/秒开"不可妥协，而"wasm 容器"是产品需求；需重新定义"迁移"目标 |

**推荐组合**：主路线（MoonBit 语义核心）+ **Phase 0 并行 B1**（用 C→wasm 验证容器/宿主/display list 链路，降低"WIT/宿主/渲染抽取"风险；即使 MoonBit 进度慢，容器叙事先成立）。**B2 作为合规备选**；B5 视体积预算。

### 5.6 停止/回退条件

- Phase 0 S1/S2 垂直切片无法在 5 周内复现，或 2000 卡性能超出 C 基线 3× 且无优化路径；
- S3 证明 0.2 无法做 UI 非阻塞网络且 0.3 链路（MoonBit async/wasmtime）不可行；
- S5 二进制/启动/内存在用户不能接受的量级；
- 工具链/依赖（0.x）破坏性变更导致 CI 不可复现且无法 pin；
- 安全/agent 协议回归无法在阶段内收敛；
- 团队/时间承诺不足（需要 1–2 人持续 6–12 个月 + 维护者）。
→ 回退到 B1/B2/B5，或回到 WebView pivot（但那违背 no-webview，需用户重新裁决）。

---

## 6. 对等验证、性能与安全

### 6.1 对等验证（oracle / 差分）

- **升级 `hncore` 为稳定差分接口**：`parse`（DOM 规范化 JSON）、`boxes`（盒几何）、`text`（runs）、`paint`（display list 可比较表示）、`render`（PNG）；保留当前子命令语义，加版本号。
- **三层差分**：
  1. DOM：规范化树等值（属性排序、空白策略按 hn 规则；`<include>`/loader 预处理后比较）；HTML5 新增隐式节点需归一化或接受差异清单。
  2. 几何/布局：盒几何容差（如 ≤0.5px 或 1ulp；跨架构确定性口径沿用 `-ffp-contract=off`）；text runs/断行。
  3. 绘制：display list 逐指令（或规范化后）对比；像素 diff（同字体/时钟/种子/光栅版本；golden PNG/VRT；当前缺，Phase 0 补）。
- **测试资产**：75 examples、37 族探针文档/断言、html5lib 8,221、WPT CSS fixtures、css_probe/layout_probe/events/canvas/anim/md/fmt/gif/lottie/three/mesh/media/...；fuzz（HTML/CSS/JS 输入、深嵌套/超大/畸形）；HTML5 错误恢复用例；`<include>`/`<link>` 回归。
- **双跑机制**：`HN_ENGINE=c|mbt`；同一 daemon/CLI 入口；`hncore` 两套后端；CI 对同一输入跑 C 与 MoonBit，输出差异报告；C 引擎冻结后作为 oracle 至少保留一个 release。
- **兼容性开关**：`hn-legacy-parse`（旧 hn 宽松解析）、`HN_ENGINE`、网络 `HN_FETCH_ALLOW` 兼容、胶囊 v1/v2 读取；新默认走 HTML5 + 权限清单。

### 6.2 性能/资源门禁（Phase 0 先定基线）

当前基线：2000 卡（196KB）parse ~4ms、layout ~11.7ms、paint ~15.5ms；daemon idle 1.8MB；app 11.7MB；启动 ~1.8ms 极小文档；app 1.56MB。MoonBit HTML parser 对**同一 2000 卡/625KB 文档** 175ms（未调优；C 子集同文档约 12ms，约 14×）；wasmtime 解析 spike RSS 24MB。**注意两份基线文档大小不同（196KB vs 625KB），比较时以"同一文档 C vs MoonBit"为准。**

建议门禁（待用户确认）：

- 冷启动（daemon 已 resident 时 open→首帧）P95 ≤ 现有 + 50ms（或按产品接受度定）；
- 2000 卡 parse ≤ 2× C（目标 1.3×）+ 单独优化计划；layout/paint 合计 ≤ 1.3× C 或做增量布局/脏矩形把热更新压到帧内；
- 真窗动画 60fps 帧时间、空闲 CPU 0%、RSS 上限（新基线，如 daemon+1 app ≤ 80MB？需拍板）；
- 二进制体积预算（20–40MB 是否可接受；可分发布/按需）；
- 跨 ABI 拷贝：display list 帧大小/频率、font measure 调用次数/缓存命中率；大文档/Canvas 场景压测；
- 字体/媒体/视频图层路径不退化；多屏/HiDPI；Linux/Windows（Phase 3）。

### 6.3 安全验证

- 能力：未授权 import 不挂载；越权调用被拒；`sys://` 逐项权限；默认拒绝。
- 网络：白名单/子域/重定向逐跳/禁 HTTPS→HTTP/私网 SSRF/DNS rebinding/超时/body 上限/并发/代理/CA；与旧 `hn_http.c` 行为对照；wasmtime hooks 测试（CVE 版本）。
- 文件/资产：preopen 根、`..`/symlink 逃逸、绝对路径、大文件、zip 炸弹（胶囊/Lottie）。
- 胶囊/daemon：签名篡改、v1 未签名、restore 执行、socket 跨用户/权限、审计。
- 资源耗尽：深 HTML/大 display list/大量资源/大 body/大图/递归 JS/内存/表/栈；fuel/限额。
- 依赖/CVE：wasmtime 48.0.11+/51.0.1+；WASI HTTP hooks；SBOM/发布清单；升级演练。
- 沙箱边界诚实声明：JS 在 host 时不受 wasm 沙箱；媒体解码器 native 攻击面；不宣称"零风险"。

---

## 7. 风险登记

| 风险 | 概率 | 影响 | 缓解 | 触发/证据 |
|---|---|---|---|---|
| MoonBit 工具链/包 0.x 破坏性变更（manifest/target/WIT 工具） | 高 | 高 | pin 版本 + 锁文件 + vendor + CI 镜像；升级专项；关键路径只用标准库/自研小包；`mizchi/wasi` 装不上是实例 | 0.10.19 旧 manifest 被拒；0.10.x 两个月一档 |
| HTML5 解析性能/行为差异（175ms/625KB；fragment 缺失；隐式节点破坏旧文档） | 高 | 中 | Phase 0 profile；html5lib/WPT；差分/兼容开关；parse 不进热路径；备选独立 parser 组件 | 实测 14× C、超线性 |
| WASI/组件/async 缺口（guest P3 已通；**宿主嵌入/`run_concurrent`/C API 无 P3+hooks**；MoonBit 官方仍 0.2） | 中–高 | 高 | 0.2 基线 + WIT 可迁移；Phase 0 做 Rust 宿主嵌入 spike；M1 Rust shim/全 Rust；不让 0.3 卡死主线 | MoonBit 官方 0.2；C API 限制；P3 仅 CLI `--invoke` 验证 |
| wasmtime 体积/启动/内存（20–40MB；RSS 24MB 起） | 高 | 高 | AOT cwasm、常驻 daemon、懒实例化、预算拍板；若不可接受走 B5/native 引擎 | 46MB CLI / 12–15MB C API |
| 16ms/布局/paint 回归（11.7+15.5ms 基线紧；MoonBit parser 慢） | 中 | 高 | 保留 native 光栅；批量 display list；增量布局/脏矩形；性能门；Phase 0 微基准 | 基线数据 |
| 字体/CJK/复杂脚本/IME（FreeType 硬编码路径；无 HarfBuzz/bidi；wasm 不能链 C 字体库） | 高 | 高 | 第一阶段 host 文本服务；IME 留 host；后续评估 mizchi/font/HarfBuzz wasm；固定字体/版本做像素基线 | `hnsoft.c:1250-1267`；ADR 同源教训 |
| JS DOM 桥兼容/延迟/重入/安全（~30 桥 + 800 行 glue；QuickJS host vs wasm；C 侧 WIT 绑定；微任务/GC/限额） | 中 | 高 | 先 host QuickJS + 被动引擎/宿主编排；Phase 2 切 quickjs-ng 独立组件；v1 id 桥 + v2 帧级 batch；句柄/中断/内存限额；不重写 JS 引擎 | quickjs-ng wasm 1.0MB/1.2–1.4×；跨组件 8.5ns/127ns；`hn_rt.c` 耦合 |
| 宿主/渲染边界重构失控（光栅目前在引擎内；`hn_cmd` 指针；视频图层/Retina/截图） | 中 | 高 | Phase 0 抽 hnsoft/hn_gpu 为 host 库 + 逐像素对账；帧一次批量；视频层 handle；display list 版本化 | `hn_cmd` 结构、`hnsoft` 编进 app |
| 范围膨胀成"兼容浏览器" | 高 | 高 | 写清支持矩阵；HTML5 仅解析/DOM；不做 WebGL/完整 CSS；新能力须服务 agent UI 定位 | README 子集冻结纪律 |
| 双栈分叉/回归/维护成本 | 高 | 中 | 冻结 C 新特性；oracle + 差分 + golden；明确 sunset；阶段门禁 | 迁移周期长 |
| 安全旧账迁移期放大（未签名胶囊、socket 无鉴权、allowlist 全放行、sys:// 宽面、CVE） | 中 | 高 | 能力清单 + 签名 + socket 鉴权 + hooks；默认拒绝；安全测试；wasmtime 升级 | 现状证据 §2.3C |
| 平台对等（Windows 缺 hnp_win32、daemon POSIX-only、Linux 媒体/GPU 路线图、Rust shim 交叉） | 高 | 中 | macOS-first；平台矩阵如实标注；Phase 3 补；不承诺未验证平台 | `docs/platforms.md` |
| 团队/时间/技能（MoonBit/Rust/WASI/Wasmtime 学习曲线；长期维护） | 中 | 高 | 1–2 人 + AI；Phase 0 学习/training；文档/ADR；评估外部贡献；控制范围 | — |
| 许可/资产（Cubism Core 闭源、QuickJS、字体/图片、MoonBit 包、js_engine） | 中 | 中 | 许可清单；Cubism 留 host/裁剪；字体随包授权；第三方包审阅 | 现有 Cubism 授权说明 |

**最可能翻车的 3 个点**（结合本轮实测更新）：

1. **宿主嵌入与 P3 并发**：guest 侧 P3 HTTP/async 已通，但 **wasmtime C API 不能驱动 P3/无 HTTP hooks**；Rust `run_concurrent` 宿主 + 事件循环/取消/背压未验证。→ Phase 0 S3 用 wasmtime 51 Rust 宿主做最小闭环；失败即锁 0.2 + 宿主异步桥/M1 Rust shim，必要时调整"最新标准"承诺。
2. **宿主/渲染边界重构失控**：光栅在引擎内、`hn_cmd` 带指针、视频图层/Retina/截图；抽库 + 跨 ABI 成本。→ Phase 0 S1 先做 display list 抽离与逐像素对账。
3. **安全与 agent 兼容同时回退**：WASI HTTP 无策略、自定义 import 新宽面、旧账未清、收紧过度断 agent 工作流。→ Phase 0 S3/S5 同时做策略与兼容测试；能力清单先行。

---

## 8. 需要拍板的问题（建议默认值）

| # | 问题 | 建议默认 | 备选/影响 |
|---|---|---|---|
| Q1 | **迁移范围**：只迁语义核心（parser/DOM/CSS/layout/paint/context/htmx/JS 桥），还是连宿主/运行时一起 MoonBit 化？ | **只迁语义核心**；宿主 native（C99 → C99+Rust shim） | 全 MoonBit 宿主：周期/风险大增，GUI/GPU/IME 仍需 C 平台层，不建议首阶段 |
| Q2 | **"HTML 超集"定义**：WHATWG HTML5 解析 + hn 扩展（不承诺网页兼容），还是目标渲染任意真实网页？ | **解析级超集 + hn 语义**；CSS/JS/布局子集；拒绝网页兼容 | 若选网页兼容：等于造浏览器引擎（年级），且与 no-webview 成本矛盾；建议回到 WebView pivot 或放弃 |
| Q3 | **WASI 基线**：0.2.12 施工 + 0.3 可迁移（Phase 0 spike），还是必须 0.3 now？ | **0.2.12 基线 + 0.3 宿主侧 spike**（guest P3 HTTP/async 已实测） | 必须 0.3：需全 Rust 宿主或 C+Rust shim，Phase 0 延长；否则不要宣称 0.3 |
| Q4 | **宿主路线**：C99+C API（M0）→ C99+Rust `hnrt` shim（M1），全 Rust 宿主，还是 MoonBit 宿主？ | **C99+C API → C99+Rust shim**（若愿重写平台层可选全 Rust）；wasmoon 仅 spike | 全 Rust 更干净但重写平台；MoonBit 宿主不成熟；C API 不能 P3/hooks |
| Q5 | **体积/启动预算**：能否接受 20–40MB 宿主、启动/内存上升？若不能，是否把 wasm 限定为应用/插件层（引擎留 native）？ | 先实测；**若"单文件秒开"不可妥协，则选 B5/native 引擎，wasm 仅扩展** | 决定整个项目是否值得做 wasm 容器；需产品裁决 |
| Q6 | **JS 放置与沙箱**：M0 host QuickJS（快、成熟、绕过 wasm 沙箱）还是直接 wasm 组件（沙箱、跨组件成本）；完整 JS 引擎还是表达式解析器？ | **保留 QuickJS；M0 native host 过渡 + 宿主编排；Phase 2 切 quickjs-ng 独立 WASI 组件；js_engine 作为 Phase 3/轻量候选；`dev` 的 `hx-vals js:` 先保留 QuickJS 语义** | 若要求"应用 JS 必须在 wasm 沙箱"：M0 就做 QuickJS wasm 组件（周期+）；若只需表达式：可受限求值器；不要重写完整 JS 引擎 |
| Q7 | **光栅归属**：host 光栅/GPU（推荐）还是把软光栅/字体也迁 wasm？ | **host 光栅 + 文本服务**；wasm 软光栅仅 headless/CI 可选 | 迁 wasm：确定性/一份代码，但 CJK 字体/16ms/质量风险大 |
| Q8 | **分支与平台**：冻结 WebView P0/P1/P2a？基线取 dev 非 WebView 提交？macOS-first 还是三平台并行？ | **冻结 WebView；`dev@3488f45` + 非 WebView 提交为基线；macOS-first**（Phase 3 补 Linux/Windows） | 三平台并行：成本/周期显著上升；Windows 宿主尚缺 |
| Q9 | **范围/时间承诺**：是否接受 6–10 个月核心、12–20 个月全量？谁维护？ | 1–2 人 + AI 持续；Phase 0 后再校准 | 资源不足：缩小到 B1/B2 或 B5 |

### 8.1 建议的下一步（2 周内可启动）

1. **拍板 Q1/Q2/Q3/Q5/Q8**（范围、HTML 超集定义、WASI 基线、体积预算、分支处置）——其余可 Phase 0 后定。
2. **分支就位**：冻结 WebView 试验；建 `feat/moonbit-wasi`；确定 C99 基线（`dev@3488f45` + 非 WebView 提交）；把 `hncore` 差分输出格式与 golden PNG/VRT 列入 Phase 0。
3. **并行启动 4 个 spike**：
   - S1：把 `hnsoft`/`hn_gpu` 抽成 host 渲染库 + 外部 display list → PNG 对账；MoonBit 最小组件开窗/收事件。
   - S2：`moonbit-community/html` + `mizchi/css` + 最小布局 → 2–3 个 example 出 display list / PNG；2000 卡性能 profile（定位 175ms 超线性根因）。
   - S3：Rust `wasmtime 51` 宿主跑 MoonBit P3 async/HTTP 最小闭环 + `WasiHttpHooks` 策略原型；同时确认 0.2 C API 路径。
   - S5：链接 wasmtime 后实测二进制/启动/内存（C API vs Rust shim）；macOS + Linux。
4. **写 ADR-002**（记录 Q1–Q9 决策）与 WIT v0（`hn:host`/`hn:engine`）；把 no-webview 约束写入 CI 检查。
5. **不要**在 Phase 0 出证据前开始大规模重写或切换默认引擎；先让 C 引擎保持出货、冻结新特性。

---

## 9. 证据与参考

### 9.1 外部标准/工具链（2026-12 时点）

- WASI 0.3（async / streams / futures，0.3.0 2026-06-11）：<https://wasi.dev/releases/wasi-p3>；0.3.3 发布：<https://github.com/WebAssembly/WASI/releases>；roadmap：<https://wasi.dev/roadmap>
- WASI 0.2（0.2.12，stable/superseded）：<https://wasi.dev/releases/wasi-p2>；语言支持：<https://wasi.dev/languages>（MoonBit 列在 0.2）
- Wasmtime 48.0.2 本机实测（CLI 46MB；`-S` 选项；内嵌 0.2.12 + 0.3.0）；发布/安全：<https://docs.wasmtime.dev/stability-release.html>、<https://github.com/bytecodealliance/wasmtime/releases>（48.0.11 / 51.0.1，2026-12-04）；CVE-2026-121440/121441（wasi-http p3，2026-11）
- Wasmtime C API：`wasmtime/component/linker.h`（`add_wasip2`/`add_wasi_http`/`add_func`）、`store.h`（`set_wasi_http`）；P3 并发 issue <https://github.com/bytecodealliance/wasmtime/issues/13705>；WASI API 文档 <https://github.com/bytecodealliance/wasmtime/blob/main/docs/WASI-api.md>
- MoonBit 组件模型教程：<https://docs.moonbitlang.com/en/latest/toolchain/wasm/component-model-tutorial.html>；FFI（wasm 无 `extern "C"`）：<https://docs.moonbitlang.com/en/latest/language/ffi.html>；async：<https://docs.moonbitlang.com/en/latest/language/async-experimental.html>
- MoonBit 生态（实测/文档）：`moonbit-community/html@0.2.5`（8,221/8,221 html5lib）、`mizchi/css@0.8.3`、`mizchi/crater`、`mizchi/font`、`mizchi/image`、`tiny-skia-moon`、`downdiness/js_engine`、`peter-jerry-ye/wasi`、`mizchi/moon_component`；见各 mooncakes 页面

### 9.2 本机实测记录

- MoonBit 工具链：`moon 0.1.20261104` / `moonc v0.10.20+65efd5b93`；`--target wasm` 产出 wasm32-wasi p1（`wasi_snapshot_preview1.fd_write`）；`--target wasm-gc` 的 `println` 走 `spectest.print_char`（wasmtime 不直接可跑）
- 组件（`wit-bindgen-cli 0.64.1` + `wasm-tools 1.264.0`，`/tmp/mb-eval`）：adder 3.2KB、echo/CJK 5.5KB；P2 HTTP+env/clocks/random **43KB**（`wasi:http@0.2.8`，本机 HTTP 200/404、100KB body、CJK）；P2 fs+TCP+DNS **34KB**（`wasi:filesystem/sockets@0.2.12`，`--dir`、`-S inherit-network=y`、`-S allow-ip-name-lookup=y`）；P3 HTTP client **180KB**（`wasi:http/client@0.3.3` async，返回 `status=200; bytes=30`）；P3 async export **37KB**；P1 hello + command adapter 20.8KB。**纯 WIT 组件无需 adapter；组件只能用 `--target wasm`**；`--encoding utf16` 必须；`println`/`@env`/`core/async` 在组件内不可用（依赖 spectest/`__moonbit_*_unstable`/`moonbitlang/async`）。
- HTML5：`moonbit-community/html@0.2.5` 编译 wasm 仅 import `wasi_snapshot_preview1.fd_write`，`wasmtime run` 解析正常；目录源 ~18k 行（不含 conformance fixtures）；性能 2000 卡/625KB 175ms（详见 engine-migration 报告；本机复测入口 `/tmp/moon-html-probe`）。
- QuickJS（`/tmp/jsrt-exp`）：quickjs-ng 0.18 `ng_Os.wasm` 714KB、`ng_O2.wasm` 1.02MB、`ng_O2.cwasm` 2.2MB；import 仅 `wasi_snapshot_preview1`（p1）；fib30 65ms / 10M loop 176ms（native 45ms/151ms，约 1.2–1.4×）；Boa 0.21.1 5.0MB、13–16× 慢；`downdiness/js_engine` 本机 wasm 构建失败、JS 目标 fib30 8,973ms。跨组件调用（MoonBit provider/consumer，`wasm-tools compose`）：u32 8.5ns/次、string 往返 127ns/次。
- 仓库语义核对：`main` 无 `hx-vals/hx-on/js:`；`dev` 的 `rt/hn_rt.c:713` 有 `js:` 前缀 QuickJS 全局求值（`hx-vals/hx-headers`），并有 `hx-select/include/confirm/push-url`；`README.md:461,655` 写 QuickJS 为 Zlib，实测许可为 MIT；events/timer 实测 72/72、59/59（文档 58 过时）。
- wasmtime 48.0.2 二进制 46MB；`/opt/homebrew/Cellar/wasmtime/48.0.2/lib/libwasmtime.{a,dylib}` + 头文件可用
- 仓库：`main@3470dbf`、`dev@ce3dbec`、`feat/genui-runtime@de13a2e`；`git rev-list --left-right --count main...dev` = `1 52`；工作树干净（仅本文档新增）

### 9.3 仓库证据索引

| 主题 | 位置 |
|---|---|
| 定位 / no-webview 边界 / 子集冻结 | `README.md:19-73`、`README.md:915-944` |
| 架构与代码地图 / 宿主协议 / 截图 / 嵌入 | `README.md:139-330` |
| 37 族探针/性能/缺口/安全现状 | `docs/roadmap.md:16-131`、`:360-384`、`:440-465` |
| 显示列表 14 指令 / 路径 | `Sources/CHtmlNative/include/hn.h:57-187`；`docs/adr-001-renderer.md` |
| 平台契约 / GPU 原语 / 媒体 / IME | `platform/hn_platform.h:109-169,209-215,385-510`、`docs/platforms.md` |
| 主机/引擎 API | `Sources/CHtmlNative/include/hn.h`、`rt/hn_rt.h` |
| runtime/htmx/QuickJS/sys | `rt/hn_rt.c`、`rt/hn_rt.h`、`rt/hn_sys.c` |
| HTTP/白名单 | `rt/hn_http.c:18-20,45-114,237-295` |
| 窗口/事件/daemon/CLI | `app/hn_app.c`、`tools/hn_daemon.c`、`tools/hn_cli.c` |
| WebView 转型动因/边界 | `dev:docs/positioning-webview-pivot.md` |
| 探针/示例 | `tools/*_probe.sh`（37 个）、`examples/*.html`（75 个） |

---

*本文是迁移评估与方案草案，不含实现改动。Phase 0 的 spike 记录、WIT 最终稿、性能/体积实测与许可清单应在下一版补齐；当前版本用于范围/方向拍板。*
