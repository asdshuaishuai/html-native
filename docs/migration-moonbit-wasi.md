# html-native → MoonBit + wasm 运行时引擎重构方案

> 状态：**草案 v0.5（方向拍板，替代 v0.1–v0.4，待评审）** · 日期：2026-12-16 · 仓库基线：`main@3470dbf`、`dev@ce3dbec`
> 范围：`main` / `dev` 的 C99 引擎线（Neb）；不含 `dev` 尖端的 Pure-WebView P0/P1 与 `feat/genui-runtime` 的 P2a 试验。
> 口径：文档内"事实"均带证据（仓库 file:line / 官方资料 / 本机实测）；"建议"与"未验证"单独标注。实验均在 `/tmp` 进行，仓库只改本文档。

**v0.4 一句话（历史表述；网络/3D 口径已在 v0.5 收窄）**：**把 C99 那套引擎整块重构为 MoonBit 编写的 wasm 引擎；引擎作为 WASI 程序运行在 wasm runtime 上，运行时直接动态解析 HTML+CSS、计算样式/布局、在 wasm 内完成绘制并呈现到桌面；没有编译步骤、没有 DSL、没有 JS；网络与 3D/空间能力作为 HTML+CSS 超集自研，充分发挥 wasm 的计算能力。**

**v0.5 本轮拍板（一句话）**：wasm 运行时改用 **Rust 生态（Wasmtime 默认，wasmi 备选）**，不用 WAMR；薄宿主尽量用 **MoonBit**；**空间能力 = 简单的 3D 场景 + 3D 网格**；WASI P1 网络不完整，**自研基础网络**（`hn:os/net` 最小原语 + wasm 内最小 HTTP/1.1），先打通基本通信；文本栈确认目标纯 wasm、Phase 1 可过渡。

---

## 0. 一页结论

**方向判断：这是一次"C99 引擎 → MoonBit/wasm 引擎"的同构重写，不是编译器工程，也不是浏览器兼容工程。**

> **一句话方案：HTML+CSS（hn 超集）源码 → MoonBit/wasm 运行时引擎直接解析（DOM/CSSOM/级联/布局/绘制）→ 自研 wasm 渲染（软光栅 + 文本栈 + 3D 场景/网格，GPU 可选加速）→ 薄宿主（Wasmtime + `hn:os` raw 原语，MoonBit 编写）→ 桌面窗口 / headless PNG。基础网络与 3D 场景/网格是超集能力，自己实现。**

### 0.1 前后几次方向为什么乱、这次定了什么

| 版本 | 主张 | 问题 | 状态 |
|---|---|---|---|
| v0.1 | native host + wasm 语义核心 | 保留 C99 设计思路、平台碎片化 | 废弃 |
| v0.2 | 全量重写为 wasm 引擎 | 方向对，但 JS/运行时选型反复 | 废弃 |
| v0.3 | 运行时增量编译 + 后端 DSL + JS 翻译器 | **过度复杂**：把运行时做成了编译器；引入编译缓存/依赖图/工具链 | **否决** |
| v0.4 | MoonBit/wasm 同构重写 C99 引擎；运行时动态解析 HTML+CSS；无编译、无 DSL、无 JS；自研网络/3D/空间超集 | WAMR 不够给力；网络/3D 口径过宽 | 被 v0.5 取代 |
| **v0.5** | **同 v0.4，但：Rust 生态 wasm runtime（Wasmtime 默认）+ MoonBit 薄宿主；空间=简单 3D 场景/网格；自研基础网络** | — | **当前** |

**四条硬边界**（一句话记住）：

1. **引擎是运行时**：源码就是应用，打开即解析、即布局、即绘制；没有构建步骤，也没有"运行时增量编译"。
2. **解析是动态的、不求助于编译产物**：HTML/CSS 在运行时直接进 DOM/CSSOM，不做 AST→DSL→wasm 的二次翻译。
3. **渲染和能力宿主在 wasm 层**：解析/布局/绘制/文本/3D/网络协议逻辑都在 wasm 引擎里；native 宿主只提供 raw 原语（窗口、输入、GPU 提交、socket、文件等）。
4. **wasm runtime 不是架构核心**：引擎是标准 wasm 模块 + WASI + 自定义 `hn:os` 导入；默认跑在 **Wasmtime**（Rust 生态），wasmi 备选，换 runtime 不影响引擎代码。

### 0.2 推荐路线（详见 §9）

| 阶段 | 内容 | 周期（1–2 人 + AI） | 出口条件 |
|---|---|---|---|
| **Phase 0** | 薄宿主（MoonBit native + C shim 绑 Wasmtime C API + `hn:os` 最小集）+ MoonBit/wasm 引擎骨架 + 最小 HTML/CSS → 布局 → 软光栅 → 窗口/PNG | 3–4 周 | 静态页在真窗/headless 渲染出来；Wasmtime 加载 MoonBit wasm + `hn:os` 链接跑通；启动/性能实测 |
| **Phase 1** | HTML/CSS 引擎核心：parser、级联、布局、绘制、display list、文本栈、事件/命中/滚动/表单、`hx-*` 声明式交互、headless 对等 | 8–12 周 | 无脚本示例/探针对等；文本与像素 diff 收敛；性能门 |
| **Phase 2** | 能力宿主补全（IME/剪贴板/通知/KV/daemon/媒体）+ **基础网络**（`hn:os/net` DNS/TCP + wasm 内 HTTP/1.1 最小客户端）+ GPU 路径 + 性能/安全收口 | 8–12 周 | macOS 真窗对等；60fps；基础网络可用；安全测试 |
| **Phase 3** | **3D 场景/网格**（CSS 3D + `<hn-scene>` + 内置几何/网格 + 光照/深度）+ Linux/Windows 宿主 + 切默认 + C99 退役 | 10–14 周 | 全量对等；平台矩阵；发布验收 |

- 工作量（粗估 ±50%，Phase 0 后校准）：**20–30 人月（10–15 个月）**。比 v0.3 少掉增量编译器/依赖图/DSL/JS 翻译器（约 8–14 人月），多出简化后的 3D 场景/网格（约 2–4 人月）。
- **这是架构重写，不是质量跃迁**：渲染质量、布局完备度、IME/CJK、文本整形仍要逐项做。
- **JS 不在本期范围**：`<script>` 不执行。C99 依赖 QuickJS 的 3 个探针与 17 个示例延后；58 个无脚本示例是首批对等资产（§10.1）。

### 0.3 本版明确不做

- 不做运行时增量编译/编译缓存/依赖图/后端 DSL（v0.3 整段删除）。
- 不做 JS 引擎/JS 翻译（`<script>` 忽略 + 诊断；后续若引入 JS 再单独立项）。
- 不做 AOT/构建时编译（应用不分发 wasm；wasm 是引擎自身的形态）。
- 不做浏览器全量兼容/WebGL/完整 CSS（HTML/CSS 超集，支持矩阵显式）。

### 0.4 待拍板

见 §11.2：本轮已拍板 5 项（Rust runtime、MoonBit 薄宿主、空间=3D 场景/网格、基础网络自研、文本栈路线）；仍待拍板的是 Wasmtime/wasmi 最终选型、引擎入口形态、TLS 时点、3D 网格格式、C99 退役与资源。

---

## 1. 这次到底做什么

### 1.1 目标

**用 MoonBit 重写 C99 引擎（Neb）的整套运行时，编译为 wasm，运行在 WASI/wasm runtime 上，直接对 HTML+CSS 做动态解析与桌面绘制。**

需要被重写的 C99 职责（现状规模，证据见 §12.3）：

| C99 模块 | 现状 | 新引擎对应 |
|---|---|---|
| `hn_html.c` / `hn_css.c` | HTML 解析、CSS 解析 | MoonBit：tokenizer/tree builder、CSS tokenizer/选择器/级联 |
| `hn_style.c` / `hn_layout.c` | 样式计算、布局 | MoonBit：计算样式、盒模型、块/flex/inline/absolute 布局 |
| `hn_paint.c` / `hnsoft.c` | 绘制指令、软光栅 | MoonBit：display list + 软光栅/文本光栅 |
| `hn_gpu.c` / `hn_cairo.c` / `hn_canvas.c` | GPU/后端/Canvas | MoonBit：渲染管线 + 可选 `hn:os/gpu` 命令提交 |
| `hn_mesh.c` / `hn_three.c` | QUAD/MESH/3D 子集 | MoonBit：3D 场景/网格（§8） |
| `hn_lottie.c` / `hn_gif.c` / `hn_png.c` / `hn_md.c` / `hn_json.c` / `hn_fmt.c` | 富媒体/格式 | MoonBit：按优先级迁（Phase 2/3） |
| `hn_context.c` | 文档/状态/事件/命中/滚动/动画 | MoonBit：运行时状态机与事件循环 |
| `hn_media.c` | 媒体元素状态机 | MoonBit：状态机；解码在宿主（`hn:os/media`） |
| `rt/hn_rt.c` / `rt/hn_http.c` | QuickJS/网络/系统桥 | MoonBit：基础网络自研（§7）；无 JS |
| `rt/hn_sys.c` / `app/hn_app.c` | 系统能力、窗口壳 | 能力宿主（§6）+ 薄宿主 |
| `platform/hnp_*.c` | 平台契约实现 | 薄宿主 raw 原语（`hn:os` 实现） |

### 1.2 不是什么

- **不是编译器工程**：没有 parser→DSL→wasm 的翻译链；没有增量编译；没有工具链随应用分发。
- **不是浏览器/WebView**：没有 WebGL、没有完整 CSS/HTML5 兼容承诺、没有 JS 引擎。
- **不是"native 引擎 + wasm 插件"**：引擎本体在 wasm 里，宿主要薄到只剩操作系统原语。
- **不是双栈发布**：C99 只作测试 oracle，不随产品发布。

### 1.3 和 C99 的关系

- **借鉴**：产品语义（布局/display list/窗口/事件/agent 协议/像素口径）、平台能力清单、探针与示例资产。
- **不借鉴**：C99 代码结构、平台 ifdef 分叉、以 C 库为中心的依赖（QuickJS/libcurl/FreeType 等）。
- **对等验证**：C99 作为产品语义 oracle；HTML/CSS 标准正确性以 html5lib/WPT 为准（§10.1）。

---

## 2. 目标架构

### 2.1 分层图

```
┌──────────────────────────────────────────────────────────────────────────────┐
│ 应用：HTML + CSS（hn 超集） + 资源                                             │
│   标准语法 + hn-* 视觉扩展 + hx-* 声明式交互/网络 + <hn-scene> 3D 场景/网格扩展   │
├──────────────────────────────────────────────────────────────────────────────┤
│ MoonBit 引擎（编译为 wasm，运行在 wasm runtime 里的 WASI 程序）                  │
│  HTML parser → DOM                                                            │
│  CSS parser → CSSOM → 级联 → 计算样式                                          │
│  style → layout → paint → display list                                        │
│  文本栈（字体解析/整形/光栅/图集） · 软光栅 · 3D 管线（几何/相机/深度/光照）        │
│  事件/命中/滚动/表单/动画 · 网络状态机（HTTP/1.1 客户端） · 3D 场景/网格          │
├──────────────────────────────────────────────────────────────────────────────┤
│ 宿主接口：WASI（fd/clock/random/args/env）+ hn:os 自定义导入（raw 原语）           │
├──────────────────────────────────────────────────────────────────────────────┤
│ 薄宿主（每平台一份，尽量 MoonBit；最小 C shim 绑 Wasmtime C API）                  │
│  wasm runtime（Wasmtime 默认 / wasmi 备选） · hn:os：window/present · input/IME   │
│  gpu · net(DNS/TCP) · fs · font bytes · media · clipboard/notify/kv/ipc           │
└──────────────────────────────────────────────────────────────────────────────┘
        ▼ 窗口（macOS/Linux/Windows） / headless PNG / 平台
```

**边界一句话**：HTML/CSS 语义、布局、渲染、文本、3D、交互、网络协议全部在 wasm 引擎里；宿主只做"操作系统有、wasm 做不了"的 raw 原语（拿窗口、收事件、提交 GPU、建 socket、读写文件、系统信息）。

### 2.2 引擎形态：WASI 程序 + `hn:os` 导入

- 引擎编译为 **wasm32-wasi 命令模块**，宿主以 `_start` 启动它；引擎内部跑自己的事件循环（`hn:os/event.poll` → 处理 → 布局/绘制 → `present`）。
- 宿主 → 引擎不需要导出函数：宿主通过 `hn:os` 的 import 函数被引擎调用（传 `(ptr,len)` 指向引擎线性内存，宿主在 Wasmtime store 里读写）。
- **本机实测支持**：MoonBit `--target wasm` 默认产物 import `wasi_snapshot_preview1.fd_write`，export `memory` + `_start`；`pkgtype(kind: "foreign_library")` + `#export_name` 可导出函数；`fn host_now() -> Int = "hn:os" "now"` 实测生成 wasm import `hn:os.now`（模块 `hn:os`、字段 `now`）。证据见 §12.2。
- **WASI 版本与网络**：MoonBit `--target wasm` 当前产物是 preview1 扁平模块；WASI P1 有 fd/clock/random/args/env，socket 仅有 accept/recv/send/shutdown（无 connect/listen），不够做客户端；完整网络在 WASI P2 `wasi:sockets`（组件模型）。所以基础网络自研：`hn:os/net` 提供最小 socket 原语，wasm 内做 HTTP/1.1。
- **备选形态**：`foreign_library` 导出 `hn_engine_init/step` 供宿主直接调用（适合嵌入已有宿主）。实测该形态不导出 memory（只有函数导出），需要额外导出内存机制，Phase 0 验证；默认走 `_start` 形态。

### 2.3 一次页面装载的生命周期

```
打开应用（源码 + manifest + 资源）
  → 读取 HTML（WASI fd / hn:os/fs）
    → 运行时动态解析 HTML → DOM（含 <include> 展开、hn 扩展属性）
      → 解析 <style>/CSS 文件 → CSSOM → 级联/计算样式
        → 布局（盒模型/块/flex/inline/absolute/滚动）
          → 绘制（display list + 文本 shaping/raster）
            → 光栅（wasm 软光栅，或 hn:os/gpu 命令缓冲）
              → present（窗口表面 / headless PNG）
                → 事件循环（输入/命中/滚动/表单/hx-*/动画/网络回调）
```

- **热更新**：文件变更 → 重新解析/布局/绘制（运行时重新走一遍管线）；不做增量编译，也不做编译缓存。是否需要保留 DOM/表单状态作为增强项，Phase 1 再评估。
- **失败不拖垮宿主**：HTML/CSS 错误按标准容错恢复；引擎 trap 由宿主捕获并重启引擎实例；诊断输出到 stderr/错误覆盖层。

### 2.4 发布形态

| 形态 | 做法 | 适用 |
|---|---|---|
| **运行时 + 源码** | 每平台一个薄宿主可执行（wasm runtime + `hn:os` 实现 + 内嵌/旁置引擎 wasm）；应用只是 HTML/CSS/资源 | 开发/agent 生成应用/分发 |
| **headless 渲染器** | 同一引擎 wasm + 软光栅；`hn render` 出 PNG / 文本 / 绘制指令 | CI/截图/服务端 |
| **嵌入宿主** | `foreign_library` 形态嵌入已有应用（Phase 0 验证） | 集成 |

**原则**：一份引擎 wasm，一份源码契约；平台差异只在薄宿主的 `hn:os` 实现里。

---

## 3. 运行时管线（无编译）

### 3.1 解析与渲染链路

| 阶段 | 输入 | 输出 | 说明 |
|---|---|---|---|
| HTML 解析 | 字节流/解码文本 | DOM 树 | tokenizer + tree builder；容错；实体；`<include>` 展开 |
| CSS 解析 | `<style>`/外链/内联 | CSSOM | tokenizer、选择器、at-rule、变量、媒体查询 |
| 级联/计算 | DOM + CSSOM | 每个节点的 computed style | 优先级、继承、初始值、`var()`、媒体查询 |
| 布局 | computed style + 视口 | 盒树（位置/尺寸/滚动） | block/flex/inline/inline-block/absolute；文本测量 |
| 绘制 | 盒树 + 样式 | display list | 矩形/文本/图片/裁剪/阴影/渐变/变换/3D 面片等 |
| 文本 | 字符串 + 字体 | 字形 runs / 图集 | 字体解析、整形、光栅、fallback |
| 光栅 | display list | 像素/纹理 | wasm 软光栅（规范实现）或 `hn:os/gpu` 命令缓冲 |
| 呈现 | 帧缓冲 | 窗口表面 / PNG | `hn:os/window.present` 或 headless 落盘 |
| 事件 | 宿主输入 | 状态变更 + 重绘 | 命中测试、冒泡、`:hover/:active/:focus`、滚动、表单原生动作 |

**关键点**：整条链路都在 wasm 引擎的一次运行中完成，没有"先编译成模块再加载"的阶段；**display list 是内部结构，不是跨进程/跨语言契约**。

### 3.2 增量性（仅渲染层，不是编译）

- dirty 标记：样式/布局/绘制脏区；滚动/动画只重绘脏矩形；display list 可保留复用。
- 文档变更（热更新）先按整页重解析验证正确性；性能不够时再引入局部重解析（HTML 片段/CSS 规则级），仍属运行时解析优化，不是编译。
- 动画/过渡：引擎插值（与 C99 一致）；确定性时钟（`HN_CLOCK`/`--advance`）保留为测试口径。

### 3.3 错误与容错

- HTML：按标准容错（错标签、错嵌套、缺失闭合）；未知标签按普通元素处理。
- CSS：未知属性/非法值丢弃该声明；未知选择器跳过该规则；不中断整页。
- 不支持的特性：诊断（console/stderr + 可选覆盖层），不静默错画。
- 引擎 trap：宿主捕获，可重启实例；不拖垮其他窗口/daemon。

---

## 4. HTML+CSS 超集（创作语法）

### 4.1 超集定义

- **HTML**：标准语法 + hn 扩展：
  - `hn-*` 属性：窗口形态（`hn-window`/`hn-title`/`hn-transparent`/`hn-frameless`/`hn-level`/`hn-spaces`/`hn-click-through`…）、视觉与媒体（`hn-theme`/`hn-mesh`/`hn-lottie`/`hn-md`/`hn-json`/`hn-csv`/`hn-cubism`…）、流式容器（`hn-stream`）。
  - `<include src>`：文件级片段引入（运行时展开）。
  - `hx-*`：声明式交互/网络（§7）。
  - 3D 扩展：`<hn-scene>`/`<hn-mesh>`/`<hn-light>`/`<hn-camera>` 等（§8）。
- **CSS**：标准语法 + hn 扩展：设计令牌 `hn-theme`、扩展动画/3D 变换/滤镜/`@keyframes` 字段、3D CSS 函数。
- **无 JS**：`<script>` 不支持（忽略 + 诊断）；内联事件属性（`onclick=`）不支持；交互全部走声明式（`hx-*`、CSS 伪类、表单原生动作、动画、`hn-*`）。
- **"超集"边界**：标准语法按支持矩阵解析/渲染；hn 扩展是加法且命名空间化；不承诺浏览器全量兼容，不做 WebGL。

### 4.2 首批支持矩阵

| 能力 | 首批（Phase 1） | 后续 |
|---|---|---|
| HTML 结构/文本/属性/实体/容错 | ✅ | — |
| `<include>` / `hn-*` 窗口与视觉扩展 | ✅ | — |
| CSS 选择器/级联/变量/媒体查询 | ✅（C99 已有子集） | 更多伪类 |
| 布局 block/inline/flex/absolute/z-index/overflow | ✅ | Grid/表格/float |
| 绘制 圆角/渐变/阴影/裁剪/变换/透明度 | ✅ | 更多滤镜/混合 |
| 文本 解析/整形/光栅/fallback/CJK | ✅（自研栈，Phase 1 可过渡宿主文本原语） | 竖排/bidi/彩色字体 |
| 事件/命中/滚动/表单控件/焦点 | ✅ | 无障碍/ARIA |
| 动画 transition/@keyframes/缓动 | ✅ | 时间轴编排增强 |
| `hx-*` 声明式交互 + `sys://` | ✅ | 基础网络（§7，Phase 2） |
| 3D CSS 变换（preserve-3d/透视/深度） | Phase 3 增强（先保 C99 子集） | 深度缓冲/3D 命中 |
| `<hn-scene>` 3D 场景/网格 | Phase 3 | glTF 导入/蒙皮/粒子 |
| 富媒体 Markdown/JSON/CSV/GIF/Lottie/媒体 | Phase 2–3 | Live2D/Cubism 决策 |
| `<script>` / JS | ❌ 不支持 | 另行立项 |
| Grid / float / 伪元素 / 完整 CSS | ❌ | 按需 |

### 4.3 自研 parser

- **HTML parser**：自研 tokenizer/tree builder（参考 html5lib 行为与测试；`moonbit-community/html` 可参考，不直接依赖运行时行为）。
- **CSS parser**：自研 tokenizer/选择器/级联；`mizchi/css` 可参考。
- **为什么自研**：引擎要的是可控的内存/错误恢复/扩展属性/性能，且要跑在 wasm 里；外部包的语义与生命周期不受我们控制。
- **不落 DSL**：解析结果直接是 DOM/CSSOM（内存结构），不存在独立的中间表示文件或编译目标。

---

## 5. 渲染与文本（wasm 内实现）

### 5.1 渲染管线

1. display list → 裁剪/变换展开 → 光栅化（软光栅 SIMD 目标，先标量）。
2. 文本：字体解析 → shaping → glyph raster → atlas → 合成。
3. 合成：图层/透明度/混合/阴影；脏矩形更新。
4. 呈现：`hn:os/window.present`（窗口）或 headless PNG。
5. 可选 GPU：display list → `hn:os/gpu` 命令缓冲（2D UI 子集：quads/tris/texture/clip/blur），软光栅作为规范实现与对账基准。

### 5.2 绘制指令（沿用 C99 的 14 类语义，重写实现）

`RECT`/`TEXT`/`IMAGE`/`CLIP_PUSH`/`CLIP_POP`/`QUAD`/`POLYGON`/`MESH`/`BITMAP`/`CLEAR_RECT`/`PDATA`/`PATTERN`/`CLIP_PATH_PUSH`/`TRIS`（对应 `Sources/CHtmlNative/include/hn.h:57-187`）。

- 软光栅是**规范实现**：GPU/其他后端向它对账，避免多后端语义漂移。
- 新增指令先加 IR + 软光栅 + 探针，再谈 GPU 加速。
- 光栅策略：解析覆盖率/SDF（圆角）、渐变 LUT、扫描线/三角、可分离模糊（阴影/滤镜）。

### 5.3 文本栈

- 字体格式：TTF/OTF/TTC/WOFF/WOFF2（Phase 1 范围先 TTF/OTF/TTC）。
- 解析/整形/光栅：MoonBit 实现（`mizchi/font` 可参考/fork）；CJK、OpenType features、fallback。
- 字形缓存：码点/字号/子像素 → 位图/SDF；atlas 打包。
- 过渡兜底：Phase 1 允许 `hn:os/text`（宿主文本原语）作为过渡，但目标态是 wasm 文本栈；同一探针同时钉两条路径。
- IME：组合状态在 wasm；宿主提供 raw IME session。

### 5.4 GPU 与确定性

- `hn:os/gpu`：2D UI 命令缓冲 + 固定管线；wasm 只提交命令与参数，不跨 ABI 传 shader 源码。
- 确定性：固定字体/时钟/种子/光栅版本；golden PNG/VRT；软光栅为 oracle，GPU 容差对账。
- 无 GPU 时永远可回退软光栅（headless/CI 口径）。

---

## 6. 能力宿主与平台

### 6.1 分层职责

| 层 | 职责 |
|---|---|
| **wasm 引擎** | 文档/DOM/样式/布局/绘制/文本/3D/事件路由/命中/滚动/表单/动画/网络协议/权限判定/窗口生命周期策略 |
| **WASI preview1** | 标准 fd 读写、时间、随机、参数/环境（尽量用标准，不重复造） |
| **`hn:os` 自定义导入** | WASI 没有或桌面不需要标准化的 raw 原语（见 6.2） |
| **薄宿主** | wasm runtime（Wasmtime 默认 / wasmi 备选）+ `hn:os` 实现 + 平台原生 API 调用；用 MoonBit native 编写，最小 C shim 绑 Wasmtime C API；不含 HTML/CSS/布局/渲染语义 |

### 6.2 `hn:os` 导入面（草案）

| 命名空间 | raw 原语 | 备注 |
|---|---|---|
| `hn:os/window` | create/destroy/move/resize/present/set_title/set_flags/scale | macOS/Linux/Windows/headless |
| `hn:os/input` | poll_event（指针/键盘/焦点/滚动/IME）/set_cursor | 每帧批量；IME 组合态事件 |
| `hn:os/event` | poll(timeout_ms) / vsync / wake | 引擎事件循环的阻塞点 |
| `hn:os/gpu` | device info / create_surface / submit(命令缓冲) / readback | 可选；不可用返回不支持 |
| `hn:os/fs` | open/read/write/stat/readdir/watch | 应用根 + 资源；权限约束 |
| `hn:os/net` | dns / tcp_connect / tcp_send / tcp_recv / shutdown | **最小集**：非阻塞 DNS/TCP；引擎内跑 HTTP/1.1 状态机 |
| `hn:os/font` | list_system_fonts / read_font_bytes | 引擎自己做解析/整形 |
| `hn:os/media` | open/decode_frame/audio_control | 解码在宿主，状态机在 wasm |
| `hn:os/system` | info/battery/clipboard/notify/open_url/ipc/kv | `sys://` 与 daemon 的底层 |
| `hn:os/diag` | log / stdout / stderr | 诊断输出 |

**约束**：
- 导入表是**能力边界**：manifest 未授权的命名空间/权限，宿主不链接/拒绝调用（默认拒绝）。
- 宿主实现可替换：Wasmtime 默认（Rust 生态、WASI P1/P2 支持、JIT/AOT、C API 成熟）；wasmi 备选（纯 Rust 解释器、启动快、体积小、确定性好）。WAMR 不在默认路线（见 §11.2 与 §12.1）。
- 薄宿主用 **MoonBit native** 写 `hn:os` 实现与事件循环；Wasmtime 的嵌入通过最小 C shim（`wasmtime` C API）或 Rust shim 完成——能用 MoonBit 的部分都用 MoonBit，只有 Wasmtime FFI 这一薄层用 C/Rust（§11.2 Q1）。
- wasm 引擎不依赖 C FFI（wasm 目标无 `extern "C"`）；所有 OS 交互走上述导入。

### 6.3 事件循环与并发

- 单线程协作式事件循环（在 wasm 内）：`hn:os/event.poll` 取输入/定时器/socket 就绪 → 更新状态 → 脏区重绘 → present。
- 网络非阻塞：`hn:os/net` 提供非阻塞 socket；引擎轮询 + 状态机推进（HTTP/1.1）。
- 无 WASI 0.3 async、无标准线程：首期不依赖；重计算（光栅/3D/字体）在引擎主循环内按帧预算切片；需要后台时由宿主提供 worker/异步桥（后续）。
- 多窗口：一窗一引擎实例，或单实例多窗；Phase 0 实测后定。

### 6.4 平台策略

- 平台差异是**配置/数据**（能力探测、字体路径、窗口 flags 映射），不是引擎代码分叉。
- 每个平台一个薄宿主 + 一致性测试；headless 宿主用于 CI/截图/服务端。
- 现有 `docs/platforms.md` 的契约能力表可作为 `hn:os` 原语清单的来源（窗口 flags/GPU/媒体等）。

---

## 7. 基础网络（自研）

**结论（本轮核实）**：WASI P1 的 socket 只有 `sock_accept`/`sock_recv`/`sock_send`/`sock_shutdown`——**没有 `connect`/`listen`**，做不了 HTTP 客户端；完整 TCP/UDP 在 WASI P2 的 `wasi:sockets`（组件模型）。所以**不能依赖 WASI 的网络能力，基础网络自己写**：`hn:os/net` 提供最小 raw socket 原语，wasm 引擎内做最小 HTTP/1.1 客户端。

### 7.1 本轮范围（先打通基本通信）

| 能力 | 首批（Phase 2） | 后续（按需） |
|---|---|---|
| 传输原语 | `hn:os/net`：DNS 解析、非阻塞 TCP connect/send/recv/shutdown | UDP、TLS、代理 |
| 协议 | HTTP/1.1 客户端：请求/响应、头部、`Content-Length`、chunked、连接关闭 | HTTPS（TLS 边界，见 §11.2）、HTTP/2、WebSocket、SSE |
| 声明式 | 现有 `hx-get/post/target/swap/trigger` + `hx-vals`/`hx-headers` | `hx-stream`（SSE/WS）、`hx-retry`/`hx-cache` 等策略属性 |
| 本地桥 | `sys://` 保持走 `hn:os/system`（不经过网络栈） | — |
| 安全 | manifest 网络权限 allowlist、默认拒绝、重定向策略、超时/大小上限 | 缓存/cookie 隔离、审计 |

- **不做**：libcurl 依赖（C99 靠 `rt/hn_http.c` 运行期 dlopen libcurl，去掉）；不做浏览器级网络兼容；HTTP/2/QUIC 后续按需。
- **为什么自己写**：WASI P1 不够；引擎内协议状态机与 DOM 更新同一事件循环；跨平台行为一致；去掉宿主 C 库依赖。

### 7.2 分工

- **wasm 引擎内**：URL 解析、HTTP/1.1 状态机（请求构造/响应解析/chunked）、重定向/超时/大小上限、响应 HTML 解析与 DOM 更新、`hx-*` 调度。
- **宿主 `hn:os/net`**：DNS 解析、非阻塞 TCP connect/send/recv/shutdown（薄宿主用 MoonBit native 调平台 socket 或系统解析器）。
- **TLS**：首期不做 HTTPS（见 §11.2 Q5）；需要时再定宿主 TLS 原语或纯 wasm。

### 7.3 安全与权限

- `.hnapp` manifest：网络权限（allowlist 主机/通配、方法、协议）、本地能力权限；默认拒绝。
- 重定向逐跳重校验；私网/回环默认拒绝；超时/响应大小/并发上限。
- 诚实声明：基础网络先求可用与可测；安全策略随能力补齐。

---

## 8. 3D 场景与网格（wasm 计算）

**定位（本轮拍板）**："空间能力"就是**简单的 3D 场景 + 3D 网格**：一套 HTML/CSS 原生的 3D 扩展，计算在 wasm 里，光栅走软光栅或 GPU 原语，无脚本声明式驱动。不做 WebGL/完整 3D 引擎。

### 8.1 与 C99 3D 的差别

| 维度 | C99 现状 | v0.5 目标 |
|---|---|---|
| CSS 3D | `transform` 3D + `preserve-3d` + 透视投影 + 画家算法深度排序 | 保留语法；深度缓冲/3D 裁剪/3D 命中；软光栅规范实现 |
| 3D 网格 | 盒四角过 4×4 矩阵 → QUAD；MESH/TRIS；`hn_three` 内置 box/plane/sphere | **通用网格**：顶点/法线/UV/索引/材质；内置几何 + 网格导入（OBJ 优先，glTF 后续） |
| 场景 | `hn_three` CPU 子集：box/plane/sphere、轨道相机、贴图、逐面 Lambert | `<hn-scene>` 声明式场景：节点层级/变换、相机、光照、网格、动画 |
| 计算位置 | C99 CPU | MoonBit/wasm（SIMD 可用时用；标量兜底；GPU 只做光栅） |
| 与 DOM 关系 | `hn-three` 元素独立渲染路径 | 3D 场景作为页面元素（参与布局/裁剪/变换/滚动），也可全屏舞台 |

### 8.2 声明式表面（草案）

```html
<hn-scene camera="perspective 45deg" background="#0b0e13" control="orbit">
  <hn-mesh geo="box" size="1 1 1" color="#4f7cff" rotate="0 1 0 30deg" />
  <hn-mesh src="model.obj" scale="0.02" />
  <hn-light type="directional" dir="-1 -2 -1" intensity="1.2" />
  <hn-light type="ambient" intensity="0.35" />
</hn-scene>
```

- CSS 侧：`perspective`、`transform-style: preserve-3d`、`translate3d/rotate3d/scale3d`、`backface-visibility`、`transform-origin` 等；3D 变换元素进入同一深度/命中体系。
- 场景节点支持 CSS 类/变量/动画（`@keyframes` 驱动旋转/位移/相机）；无脚本。
- 网格：`<hn-mesh>` 属性或导入文件（顶点/法线/UV/索引）；内置盒/平面/球/圆柱；材质颜色 + 贴图。
- 场景能力：相机（透视/正交、orbit/固定）、深度缓冲、光照（Lambert/Blinn-Phong 起步）、3D 命中测试、场景内节点层级变换。

### 8.3 渲染管线（wasm 计算 + 可选 GPU）

1. 场景图更新（变换/层级/相机）→ 视锥/裁剪。
2. 顶点处理：模型变换、相机、透视、光照在 wasm 内算。
3. 光栅：软光栅（深度缓冲/插值/纹理采样/透明混合）作为规范；`hn:os/gpu` 命令缓冲（tris/texture/depth/blend）加速。
4. 合成：与 2D display list 按深度/层合成。
5. 确定性：固定时钟/种子/光栅版本；软光栅为 oracle，GPU 容差对账。

### 8.4 范围纪律

- 首批只做：CSS 3D 增强 + `<hn-scene>` + 内置几何/OBJ 网格 + 方向光/环境光 + 轨道相机 + 贴图 + 动画。
- 不做：自定义 shader/GLSL、完整 PBR/IBL、骨骼蒙皮/粒子（按需后置）、WebXR、glTF（后续按需）。
- 性能预算：3D 帧内计算在 wasm 主循环按帧切片；大场景用 GPU 光栅 + wasm 几何/光照。

---

## 9. 迁移策略：同构重写

### 9.1 原则

1. **引擎是运行时**：动态解析 HTML+CSS；无编译、无 DSL、无 JS。
2. **垂直切片先行**：先打通"HTML/CSS → DOM → 级联 → 布局 → 软光栅 → 窗口/PNG"，再铺功能面。
3. **接口先行**：先定 `hn:os` 原语与 WASI 使用边界，再写引擎与宿主；宿主一致性测试。
4. **渲染/文本/3D/网络自己实现**：C99 只作 oracle；不引入 JS 引擎/浏览器内核。
5. **C99 冻结**：只作行为 oracle；不双栈发布；Phase 3 退役。
6. **范围纪律**：HTML/CSS 超集，不做浏览器全量兼容。

### 9.2 Phase 0（3–4 周）：薄宿主 + MoonBit/wasm 引擎骨架

- **薄宿主**：**MoonBit native 宿主** + 最小 C shim 绑 **Wasmtime C API**（`wasmtime.h`/`wasm.h`/`wasi.h`；本机已装 wasmtime 48.0.2 / wasm-tools 1.264.0 / wit-bindgen 0.64.1）；`hn:os/window`/`event`/`input`/`fs`/`diag` 最小实现（macOS + headless）。
- **引擎骨架**：MoonBit wasm 程序（`_start` 事件循环）；最小 HTML parser + CSS parser + 级联 + 块布局 + 矩形/文本 + 软光栅 + present。
- **第一周先验（未实测，最大假设）**：`moon build --target wasm` 产物在 Wasmtime 中加载/实例化/调用 `_start`，正确链接 `wasi_snapshot_preview1`：直接 `fd_write`；`hn:os` 导入通过 Wasmtime linker 注册 host func，宿主在回调里读写引擎内存 `(ptr,len)`。本机已实测导出/导入语法（§12.2）与 Wasmtime 工具链安装，**未实测 Wasmtime 实例运行**。
- **实测项**：宿主二进制体积、启动/常驻内存（对比 C99 的 1.56MB/11.7MB）；wasm 引擎体积；页面解析/布局/光栅耗时；热更新整页重载耗时；Wasmtime 冷启动。
- **出口**：静态页（文本/矩形/图片）在真窗与 headless PNG 渲染出来；事件循环可响应点击/关闭；go/no-go。

### 9.3 Phase 1（8–12 周）：HTML/CSS 引擎核心

- HTML parser（含容错/实体/`<include>`/`hn-*`）；CSS parser/选择器/级联/变量/媒体查询。
- 布局：block/inline/inline-block/flex/absolute/z-index/overflow/滚动；文本测量与换行。
- 绘制：14 类 display list；圆角/渐变/阴影/裁剪/变换/透明度/动画过渡与 `@keyframes`。
- 文本栈：TTF/OTF/TTC 解析、整形、光栅、图集、fallback、CJK（可先用 `hn:os/text` 过渡）。
- 事件：命中测试、冒泡、`:hover/:active/:focus/:checked/:disabled`、表单控件原生动作、滚动、键盘/输入、IME 基础。
- `hx-*` 声明式交互 + `sys://` 本地桥（不含网络传输，先走 `hn:os/system`）。
- headless `hn render` PNG；C99 差分；58 个无脚本示例 + 其余 33 个探针的对等。
- **出口**：无脚本示例/探针对等；像素/几何/文本 diff 收敛；性能门；日用品应用可用。

### 9.4 Phase 2（8–12 周）：能力宿主 + 基础网络 + 性能/安全

- 能力宿主补齐：剪贴板/通知/系统信息/KV/daemon 协议/权限/媒体状态机与解码宿主；窗口 flags（transparent/frameless/level/spaces/click-through）；HiDPI。
- **基础网络**：`hn:os/net`（DNS + 非阻塞 TCP）；wasm 内最小 HTTP/1.1 客户端；`hx-*` 现有语义全接；manifest 网络权限/策略；超时/大小/重定向。
- GPU 路径：`hn:os/gpu` 命令缓冲 + Metal 实现；软光栅对账；headless 永远软光栅。
- 性能收口：冷启动、2000 卡 parse/layout/paint、60fps、空闲 CPU、内存；SIMD 可用性评估。
- 安全：权限默认拒绝、路径逃逸、资源耗尽、网络 SSRF/重定向、字体/媒体解析攻击面。
- **出口**：macOS 真窗对等；基础网络可用；60fps；安全测试；性能门。

### 9.5 Phase 3（10–14 周）：3D 场景/网格 + 平台 + 切默认

- 3D 场景/网格：CSS 3D 深度缓冲/3D 命中；`<hn-scene>`；内置几何/OBJ 网格；方向光/环境光；轨道相机；与 DOM 合成。
- Linux/Windows 薄宿主（同一 `hn:os` 契约）；`hn:os/gpu` GL/D3D11 后续。
- 富媒体：Markdown/JSON/CSV 直染、GIF、Lottie、媒体元素；Live2D/Cubism 决策。
- `.hnapp`/权限/签名；daemon 协议；默认引擎切换；C99 退役（保留为测试 oracle 分支）。
- **出口**：全量探针/示例（除 JS 依赖）/跨架构确定性；平台矩阵；发布验收。

### 9.6 工作量与角色

| 工作包 | 人月 |
|---|---|
| Phase 0 薄宿主/Wasmtime/`hn:os`/垂直切片 | 1–2 |
| HTML/CSS parser/级联/布局/绘制/context/表单 | 6–9 |
| 文本栈（解析/整形/光栅） | 3–5 |
| 软光栅/GPU 提交/动画 | 3–5 |
| 基础网络（DNS/TCP + HTTP/1.1 最小客户端 + 权限） | 1–2 |
| 能力宿主/daemon/系统桥/安全 | 2–4 |
| 3D 场景/网格（CSS 3D/场景/内置网格/光照） | 2–4 |
| 富媒体/平台宿主/发布/差分 | 2–4 |
| **全量（含重叠，不相加）** | **20–30 人月（10–15 个月）** |

- 瓶颈：文本栈质量/性能、软光栅性能、基础网络协议边界、3D 场景/网格质量、薄宿主的跨平台一致性。
- AI 可压缩编码，不压缩验证；差分/探针/golden 是生命线。

### 9.7 停止/回退条件（不是回退 C99）

- Phase 0：Wasmtime 加载 MoonBit wasm 或 `hn:os` 链接跑不通；启动/常驻内存无法接受；软光栅性能不达标且 GPU 路径不可用。
- Phase 1：文本栈质量/性能无法收敛；布局/绘制 diff 无法收敛；MoonBit wasm 目标限制成为硬阻塞。
- 工具链：MoonBit 0.x 破坏性变更导致 CI 不可复现。
- 安全/协议：权限/网络策略/agent 协议回归无法收敛。
- **回退方向**：同一架构改用 Rust/C++ 编译 wasm（引擎仍是 wasm 运行时 + `hn:os`）；或缩小范围（先 macOS/先无 3D/先无网络）；**不回退 C99 双栈，也不回到 v0.3 的编译式方案**。

---

## 10. 验证、性能与安全

### 10.1 对等验证（C99 作 oracle）

- **三层差分**：DOM 规范化等值；盒几何/文本 runs 容差；display list 逐指令/像素 diff。
- **oracle 边界**：C99 只对产品语义（布局/display list/窗口/事件/像素）作 oracle；HTML/CSS 标准正确性以 html5lib/WPT 为准。
- **资产**：
  - 75 个 HTML 示例（含 fixtures）+ 6 CSS；其中 **58 个无 `<script>`** 可首批对等；17 个含 `<script>` 延后（§12.3）。
  - 37 个探针；**3 个强依赖内联 JS**（`canvas_probe`/`events_probe`/`timer_probe`），`sysbridge_probe` 仅测转义，`media_probe`/`wasm_probe` 只在注释提到 QuickJS；无脚本探针首批对等。
  - html5lib 测试集、WPT CSS fixtures、golden PNG/VRT。
- **不双栈发布**：C99 只用于测试，不进产品运行时。

### 10.2 性能/资源门禁

- 冷启动（首载：解析+布局+首帧）P95 ≤ 现有 + 50ms（或按产品接受度）。
- 2000 卡 parse ~4ms / layout ~11.7ms / paint ~15.5ms 为 C99 基线（§12.3）；首版目标 ≤ 1.5× C99，无 SIMD 时允许放宽，SIMD/GPU 后收口。
- 60fps 真窗动画；空闲 CPU 0%；RSS 上限（新基线，需拍板）。
- 引擎 wasm 体积 + 薄宿主体积预算；Wasmtime 嵌入体积/启动实测（Phase 0）。
- 字体/媒体/视频图层不退化；多屏/HiDPI；Linux/Windows。

### 10.3 安全验证

- 能力：未授权 `hn:os` 命名空间/权限不链接/拒绝；`sys://` 逐项权限；默认拒绝。
- 网络：allowlist/子域/重定向逐跳/禁 HTTPS→HTTP/私网 SSRF/DNS rebinding/超时/body 上限/并发/代理/CA。
- 文件/资产：preopen 根、`..`/symlink 逃逸、绝对路径、大文件、zip 炸弹。
- 引擎隔离：wasm 内存隔离 + 宿主捕获 trap + 资源限额（内存/栈/fuel）；引擎崩溃不影响其他窗口/daemon。
- 依赖/CVE：Wasmtime/wasmi 版本 pin；SBOM；升级演练。
- 诚实声明：字体/媒体解码器/TLS 仍是攻击面；不宣称"零风险"。

---

## 11. 风险与待拍板

### 11.1 风险登记

| 风险 | 概率 | 影响 | 缓解 |
|---|---|---|---|
| MoonBit wasm 目标限制（SIMD 实验/无标准线程/无 C FFI） | 中 | 高 | 引擎纯 MoonBit + 宿主 raw 原语；SIMD 可用时启用；标量兜底；Phase 0 先验 |
| 软光栅性能/内存不及 C99 | 中 | 高 | SIMD/分块/脏矩形；GPU 命令缓冲；性能门；Phase 0 实测 |
| 文本栈质量/性能（字体解析/整形/CJK） | 高 | 高 | 参考/fork `mizchi/font`；golden；Phase 1 可过渡 `hn:os/text` |
| 基础网络实现复杂（HTTP 边界/重定向/分块） | 中 | 中 | 首期限 HTTP/1.1 最小客户端 + 测试矩阵；TLS/WS 后置 |
| 3D 场景/网格范围膨胀 | 中 | 中 | 支持矩阵；首批内置几何/OBJ+简单光照；不做 shader/glTF/WebXR |
| Wasmtime 宿主集成（MoonBit native 通过 C shim 调 Wasmtime C API） | 中 | 高 | Phase 0 先验；必要时薄宿主改 Rust（Wasmtime 原生 Rust API）；C API 成熟 |
| Wasmtime 体积/冷启动（相对于 C99 1.56MB 产物） | 中 | 中 | 实测后定预算；wasmi 备选（解释器、启动快、体积小） |
| 薄宿主跨平台一致性 | 中 | 中 | 一份 `hn:os` 契约 + 每平台一致性测试；headless 宿主统一 CI |
| 无 JS 的能力缺口（17 示例/3 探针） | 高 | 中 | 明确不在本期；声明式超集覆盖常用交互；后续单独立项 |
| 范围膨胀成浏览器 | 高 | 高 | 支持矩阵；标准语法优先；不做 WebGL/完整 CSS |
| C99 oracle 漂移/双栈诱惑 | 中 | 中 | C99 冻结；只作 oracle；不双栈发布 |
| 团队/时间/技能 | 中 | 高 | 1–2 人 + AI；Phase 0 校准；外部贡献 |

**最可能翻车的 4 个点**

1. **MoonBit wasm + Wasmtime 的实际集成**：导出/导入语法已实测，但 `_start` 事件循环、宿主内存访问、`hn:os` 在 Wasmtime linker 里的注册、WASI 能力组合未实测；Phase 0 第一周必须验证。
2. **软光栅与文本栈性能/质量**：wasm 无 SIMD 时软光栅是纯标量，CJK 字体解析/整形是硬骨头；必须早测，必要时 GPU + 宿主文本过渡。
3. **基础网络**：HTTP/1.1 边界条件（分块/重定向/超时/大小）；要限定协议面并做测试矩阵。
4. **3D 场景/网格质量**：深度缓冲、光照、网格与 DOM 合成的观感与性能；按支持矩阵收敛。

### 11.2 待拍板

| # | 问题 | 结论（v0.5） | 备注 |
|---|---|---|---|
| Q1 | **薄宿主语言** | **能用 MoonBit 就用 MoonBit**：`hn:os` 实现与事件循环用 MoonBit native；Wasmtime 嵌入用最小 C shim（Wasmtime C API）或 Rust shim | 纯 MoonBit 无法直接调 Wasmtime（WASM 引擎本身不是 MoonBit 库）；C/Rust shim 只做 FFI 薄层 |
| Q2 | **wasm runtime** | **Rust 生态：Wasmtime 默认，wasmi 备选**；不用 WAMR | Wasmtime：JIT/AOT、WASI P1/P2、C API 成熟；wasmi：纯 Rust 解释器、启动快、体积小；Phase 0 实测后定默认 |
| Q3 | **引擎入口形态** | WASI 命令 `_start` + `hn:os` 导入 | `foreign_library` 导出 API（实测不导出 memory，需补机制） |
| Q4 | **文本栈路线** | **确认**：目标纯 wasm 文本栈；Phase 1 允许 `hn:os/text` 过渡 | 已拍板 |
| Q5 | **网络与 TLS** | **确认**：WASI P1 socket 不完整 → 自研 `hn:os/net` 最小原语 + wasm 内最小 HTTP/1.1；TLS 首期不做 | 后续按需定宿主 TLS 原语或纯 wasm；HTTPS 不是首期门槛 |
| Q6 | **3D 范围** | **确认**："空间能力"=简单 3D 场景 + 3D 网格：CSS 3D 增强 + `<hn-scene>` + 内置几何/OBJ 网格 + 基础光照；不含 shader | glTF/蒙皮/粒子按需后置 |
| Q7 | **JS 时点** | 本期不做；`<script>` 诊断忽略 | 后续单独立项 |
| Q8 | **C99 退役** | Phase 3 退役；之前只作 oracle | 保留运行时回退：双栈/碎片化，不建议 |
| Q9 | **范围/资源** | 1–2 人 + AI，10–15 个月；Phase 0 校准 | 资源不足：缩范围/延后平台，不回退 C99/编译式 |

---

## 12. 证据与参考

### 12.1 wasm runtime / WASI 事实

- **本轮核实（2026-12-16）**：
  - **WASI 0.1 / Preview 1**（`wasi_snapshot_preview1`，45 个函数）：有 args/env、clocks、fd、paths、poll_oneoff/proc_exit/sched_yield、random、**sockets 仅 `sock_accept`、`sock_recv`、`sock_send`、`sock_shutdown`**——**无 listen / connect，无 HTTP**（来源：<https://wasi.dev/releases/wasi-p1>）。核心模块级 API，不支持组件模型。
  - **WASI P2 `wasi:sockets`**（组件模型）：`instance-network`、`ip-name-lookup`、`network`、`tcp-create-socket`、`tcp`、`udp-create-socket`、`udp` 等接口（来源：<https://docs.rs/wasmtime-wasi/latest/wasmtime_wasi/p2/index.html>、`…/sockets/index.html`）。Wasmtime 的 `wasmtime-wasi` P2 模块基于 tokio + cap-primitives 实现；Wasmtime 默认不允许网络，需要显式开启（如 `inherit_network` / `-Sinherit-network`）。
  - **Wasmtime**：Rust 生态；Cranelift JIT + AOT；WASI P1/P2；C API（`wasmtime.h` / `wasm.h` / `wasi.h`；C++ 头文件 `wasmtime.hh`）；组件模型 C API 存在（如 `wasmtime_component_*`）。体积/冷启动待 Phase 0 实测（网上资料常称 20–40MB，需以本机产物为准）。
  - **wasmi**：`wasmi-labs/wasmi`，纯 Rust WebAssembly 解释器，面向嵌入式/受约束环境，强调确定性；有 `wasmi_wasi` 提供 WASI preview1 支持。
  - **WAMR**：Bytecode Alliance 项目；体积小（classic interpreter ≈56.3KB、fast interpreter ≈58.9KB、AOT ≈29.4KB；cortex-m4f 文本段）；但本轮按用户判断不作为默认 runtime（"不够给力"）。
  - **本机工具链**：`wasm-tools 1.264.0`、`wit-bindgen 0.64.1`、`wasmtime 48.0.2`、`cargo 1.98.1`、`rustc 1.98.1` 已安装。
- MoonBit 组件/网络现状：MoonBit 可通过 `wit-bindgen`（moonbit 分支）+ `wasm-tools component embed/new` 构建组件；示例用 `wasi:http` 0.2.0（来源：<https://www.moonbitlang.com/blog/component-model>、<https://component-model.bytecodealliance.org/language-support/building-a-simple-component/moonbit.html>）。`moon build --target wasm` 当前产物是 core module（preview1 导入），不是组件；走 P2 需额外组件化步骤（Phase 0 验证再定）。
- 参考：<https://wasi.dev/releases/wasi-p1>、<https://docs.wasmtime.dev/c-api>、<https://docs.rs/wasmtime-wasi/latest/wasmtime_wasi/p2/index.html>、<https://github.com/wasmi-labs/wasmi>、<https://github.com/bytecodealliance/wasm-micro-runtime>。

### 12.2 MoonBit 事实（本机实测/文档）

- 工具链：`moon 0.1.20261104`；target：`wasm / wasm-gc / js / native / llvm / all`。
- `--target wasm` 当前产物是 **core module**（import `wasi_snapshot_preview1.fd_write`，export `memory` + `_start`），不是组件；组件需 `wit-bindgen` + `wasm-tools component embed/new` 额外步骤（Phase 0 验证）。
- 本机组件化工具链：`wasm-tools 1.264.0`、`wit-bindgen 0.64.1`、`wasmtime 48.0.2`、`rustc 1.98.1` 已装。
- **本机实测（2026-12-16，`/tmp/mb-wasm-spike`）**：
  - `moon new` 默认项目 `moon build --target wasm` 成功；产物 import `wasi_snapshot_preview1.fd_write`，export `memory`（initial 1 page）与 `_start`。
  - `pkgtype(kind: "foreign_library")` + `#export_name("hn_add")` 的包构建 wasm：export `hn_add`；宿主内存未导出（只导出函数）。
  - `fn host_now() -> Int = "hn:os" "now"` 实测生成 wasm import `hn:os.now`（模块 `hn:os`、字段 `now`）；`= "now" "hn_os"` 生成 `now.hn_os`（第一串为模块，第二串为字段）。
  - `--target wasm` 与 `--target wasm-gc` 均可构建；本方案统一走 `--target wasm`（wasm32-wasi p1）。
- **MoonBit native**：`--target native` 可出静态库 `.a/.lib`；host 必须先调 `moonbit_init()`；C FFI 用 `extern "C"` + `native-stub` + `moon.pkg` 的 `cc-link-flags`；历史上实测 `foreign_library` 静态库 + C host 调 `moonbit_init()`/`mb_add` 成功（`native.a` 601KB、host 129KB）。
- **无 C FFI（wasm）**：wasm 目标不支持 `extern "C"`；C 库只能独立组件或重写 —— 引擎需纯 MoonBit + 宿主导入。
- SIMD `v128` experimental；无标准线程 API；async 实验性；WASI 0.3 async 不作首期依赖。
- 生态：`moonbit-community/html`、`mizchi/css`、`mizchi/font`、`mizchi/image`、`tiny-skia-moon` 等；可参考/fork，主路径自研 parser/渲染。

### 12.3 仓库证据（C99 现状）

- 引擎 `Sources/CHtmlNative/`：.c/.h 合计 26,698 行（含 `include/hn.h` 832 行）；`rt/` 5,606 行；`platform/` 5,491 行；`app/` 1,608 行。
- display list 14 类 `HN_CMD_*`：`Sources/CHtmlNative/include/hn.h:57-187`；`docs/adr-001-renderer.md`。
- 平台契约：`platform/hn_platform.h`；`docs/platforms.md`（窗口 flags/GPU Metal v1 离屏 readback/媒体/文本 FreeType/3D/QUAD 等）。
- 3D：`docs/threejs-support.md`（CSS 3D/QUAD 子集、`hn_three.c` CPU 场景 box/plane/sphere、轨道相机、贴图、画家排序；无 glTF/粒子/通用 PBR）。
- JS：`rt/hn_rt.c` 内嵌 QuickJS（`HN_HAVE_QUICKJS`，~2.6MB 静态链接；`<script>` 求值；桥 `hnSetText`/`hnSetValue` 等）；无 `<script>` 时零开销。C99 内嵌 JS 不是 v0.4 的目标。
- 网络：`rt/hn_http.c` 运行期 `dlopen` libcurl（`/usr/lib/libcurl.dylib`、`libcurl.so.4`）；`hx-*` 由运行时解释、transport 可注入；`sys://` 本地桥。
- 文本：`hnsoft.c`/`hn_gpu.c` 用 FreeType；系统字体路径列表（PingFang/Hiragino/STHeiti/Noto/WQY/DejaVu/微软雅黑/黑体）。
- 资产：examples 75 HTML（含 fixtures）+ 6 CSS；**58 个无 `<script>`**、17 个含 `<script>`；`tools/*_probe.sh` 37 个；3 个探针强依赖内联 JS（`canvas_probe`/`events_probe`/`timer_probe`）。
- 性能基线：2000 卡 196KB parse ~4ms、layout ~11.7ms、paint ~15.5ms；空闲 CPU 0%。
- 安全现状：无显式沙箱；`HN_FETCH_ALLOW` 缺省全放行；`.hnapp` 未签名；daemon socket 无 peer 鉴权；`sys://` 宽面。

### 12.4 参考

- Wasmtime：<https://wasmtime.dev/>、<https://docs.wasmtime.dev/c-api>
- wasmi：<https://github.com/wasmi-labs/wasmi>
- WASI 0.1 发布说明：<https://wasi.dev/releases/wasi-p1>
- wasmtime-wasi P2：<https://docs.rs/wasmtime-wasi/latest/wasmtime_wasi/p2/index.html>
- MoonBit FFI：<https://docs.moonbitlang.com/en/latest/language/ffi.html>
- MoonBit 组件模型：<https://docs.moonbitlang.com/en/latest/toolchain/wasm/component-model-tutorial.html>
- html5lib：<https://github.com/html5lib/html5lib-tests>
- WPT：<https://github.com/web-platform-tests/wpt>

---

*本文是迁移方案 v0.5，不含实现改动。v0.3 的增量编译/后端 DSL/JS 翻译器方向已整体废弃；v0.5 拍板了 Rust runtime（Wasmtime 默认 / wasmi 备选）、MoonBit 薄宿主、空间=3D 场景/网格、基础网络自研、文本栈路线。Phase 0 的 spike 记录、`hn:os` 最终接口、Wasmtime 集成与性能/体积实测应在下一版补齐。*
