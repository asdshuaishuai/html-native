# ADR-002：MoonBit/wasm 全能桌面 Agent UI 引擎 —— 路线 A（无页面 JS）+ HTML-in-Canvas

> 状态：**已定稿（方向拍板）** · 日期：2026-12-24 · 决策人：项目所有者
> 前置方案：`docs/migration-moonbit-wasi.md`（v0.5 架构重写方案）；本文在其之上拍板产品北极星、HTML-in-Canvas 合成范式与落地路线，替代 `docs/roadmap.md` §8–9 的旧 C99 主线定序。
> 引擎基线：分支 `feat/moonbit-wasm-engine` 的 MoonBit → WASM 新引擎（`engine/` + `host/`）。C99 旧引擎仅作为像素/语义 oracle，不再演进、不随新引擎产品发布。

---

## 1. 决策一句话

**做一个全能型桌面级 Agent UI 引擎：以 MoonBit 编写并编译为 WASM 自研渲染引擎，页面侧坚持声明式路线 A（HTML/CSS 超集 + `hx-*` + `sys://` + A2UI，明确不内嵌页面 JS），并以转正后的 HTML-in-Canvas（HTML-in-Canvas，Chrome 157 正式版口径）作为核心合成范式，让活 HTML 界面与 2D 画布、3D 场景/纹理在同一渲染体系内组合。**

## 2. 为什么这样选

### 2.1 为什么坚持无页面 JS（路线 A），而不是把 JS 引擎塞进 wasm

- 新引擎的核心差异化是：**WASM 内存隔离 + 宿主可锁死的能力沙箱（`hn:os` 导入面）+ 声明式超集**。一旦允许页面执行任意 JS，DOM 双向桥、脚本安全边界、跨语言回调成本会重新把架构拖回浏览器运行时。
- 浏览器里的 HTML-in-Canvas 之所以需要 JS（`c.onpaint = () => ctx.drawElementImage(...)`），是因为 JS 是网页作者驱动画布的接口；**在本引擎里，WASM 本身就是“浏览器宿主编排器”**——DOM、样式、布局、软光栅 `Canvas`、3D 纹理与命中都在同一地址空间内，重绘与合成由引擎自动完成，页面作者（人或 agent）只写声明式 HTML/属性。

### 2.2 标准口径：按 Chrome 157 转正版，不按早期 Origin Trial 草案

事实依据：[Chrome 157 官方发布博客（2026-10-26）](https://developer.chrome.google.cn/blog/html-in-canvas?hl=en)、[HTML-in-Canvas API 参考](https://html-in-canvas.dev/docs/api-reference/)。

| 维度 | Chrome 157 转正口径 | 本引擎采纳方式 |
|---|---|---|
| 画布开启 | `<canvas content="drawable">`（取代旧 `layoutsubtree`） | 原样支持 `content="drawable"` |
| 可绘制子元素 | 直接子元素带 `drawable` 属性 | 原样支持 `drawable` |
| 2D 绘制 | `ctx.drawElementImage(el, ...)`，3/5/9 参重载同 `drawImage`；忽略子元素自身 CSS transform；裁剪到 border box；**2D 命中与无障碍由引擎自动同步**（不再返回 DOMMatrix） | 用声明式 `hn-draw` 承载重载参数；命中/几何同步由引擎原生完成（见 §3.3） |
| 3D 纹理 | `texElementSubImage2D` / `drawElementImageToTexture`（写入预分配纹理）；`canvas.updateElementGeometry(el, {canvasTransform})` 同步 3D 命中几何 | `<hn-mesh hn-tex="#id">` 绑定 `drawable` 子树快照为活纹理；内部记录正/逆变换矩阵同步命中 |
| 更新信号 | `paint` 事件（`changedElements`）+ `requestPaint()` + `ElementImage` 快照 | 引擎内部 `dirty_subtrees` 集合 + 子树快照缓存（`SubtreeSnapshot`），DOM/样式/滚动变更自动标脏重绘 |
| 3D 生态形态 | `THREE.HTMLTexture` 等把 DOM 作为材质贴图 | 对齐 `<hn-mesh>` 材质贴图来源，使 HTML UI 可存在于 3D 空间、玻璃/反射材质内 |

---

## 3. 目标架构

### 3.1 分层职责

```
页面源码（HTML + CSS 超集 + hx-* + sys://，无 <script>） / A2UI JSON（上层进料）
  ↓
MoonBit/wasm 引擎（同一实例、同一事件循环）
  ├─ DOM / CSSOM / 级联 / 布局 / 文本栈（已有）
  ├─ HTML-in-Canvas 编排器（新增，取代浏览器侧 onpaint JS）
  │    ├─ drawable 子树独立样式/布局 → 离屏 Canvas 快照（内部 SubtreeSnapshot，对应 ElementImage）
  │    ├─ 脏跟踪（DOM 变更 / hx swap / 表单输入 / 动画 → dirty_subtrees，对应 changedElements）
  │    └─ 放置与合成：hn-draw（2D 放置）· hn-tex（3D 活纹理）
  ├─ 几何与命中同步：PlacedElement 正/逆矩阵（2D CTM、3D 投影、DOM 命中反变换、IME 光标正变换）
  └─ 绘制后端：软光栅 Canvas（规范实现与 oracle） + hn:os/gpu 命令缓冲（可选加速）
  ↓
hn:os raw 原语（window / input / event / net socket / system / gpu）→ 薄宿主（macOS / Linux / Windows）
```

### 3.1.1 平台抽象边界（2026-12-29 收口）

通用宿主 `host/hn_host.c` 与平台的边界收敛为三个接口头，`hn_host.c` 内已无任何 `#ifdef __APPLE__` 或 macOS 专属系统调用：

| 抽象接口 | 头文件 | macOS 实现 | 可移植回退 |
|---|---|---|---|
| 窗口与输入事件 | `hn_window.h` | `hn_window_macos.c`（Cocoa/AppKit） | `hn_window_stub.c` |
| 文本整形 / 光栅回退 | `hn_text.h` | `hn_text_macos.c`（CoreText） | `hn_text_stub.c` |
| OS 服务（内存 / 电量 / 剪贴板 / open / notify / 自身路径 / RSS） | `hn_platform_os.h` | `hn_platform_os_macos.c` | `hn_platform_os_stub.c` |

引擎侧只依赖标准 WASI Preview1 与 `hn:os` 抽象 ABI（完整清单与自动对账见 `docs/hn-os-abi.md`）。移植新平台只需按三个接口头实现对应文件（并在 `build.sh` 选用）＋提供 WASI 宿主，无需改动 `hn_host.c` 与引擎；`HN_FORCE_STUB=1` 可在任意平台构建可移植 stub 宿主做回归（`spikes/platform/run_stub.sh`）。

### 3.1.2 无感出现（Non-intrusive appearance，2026-12-29）

- `hn-glass` 玻璃窗**默认以 `NSPanel` 非激活形态出现**（`NSWindowStyleMaskNonactivatingPanel` + `becomesKeyOnlyIfNeeded` + `floatingPanel`，只 `orderFrontRegardless`，不走 `makeKeyAndOrderFront`/`activateIgnoringOtherApps`）：不激活本 App、不抢 key window/键盘焦点，**前台 App 在打开前/中/后保持不变**（宿主日志 `key=0 active=0`）。`hn-presence=ghost` 不占 Dock。
- **不影响鼠标**：无感窗口出现位置若盖在鼠标指针上，会在显示前先挪到指针下方/上方（屏幕可见区内允许时），避免截获用户正要点的鼠标事件；不移动指针本身。
- 显式开关：`hn-activate="1"` 让玻璃窗退回普通激活窗口路径；`hn-activate="0"` 让普通窗也强制无感出现；`hn-click-through` 可让纯展示窗鼠标穿透给下方窗口。
- 验证：`spikes/interaction/run_glass_e2e.py`（16/16），含 NSPanel 非激活 / `key=0 active=0` / 前台 App 不变 / 光标避让 / 满屏绿色 backdrop 上的圆角透出断言。

### 3.2 声明式语法（扩展属性命名，已拍板）

严格使用标准属性标识“可绘制”关系；放置参数沿用 `hn-*` 扩展属性命名空间：

```html
<canvas id="stage" content="drawable" width="800" height="500">
  <section id="panel" drawable hn-draw="20 30 360 240">
    <!-- 普通 HTML/CSS/表单/hx 子树，独立排版与绘制 -->
  </section>
  <div id="hud" drawable hn-draw="600 20">…</div>
</canvas>

<hn-scene camera="perspective 45deg">
  <hn-mesh geo="plane" hn-tex="#panel" size="3.6 2.4" rotate="0 1 0 25deg" />
</hn-scene>
```

- `hn-draw="dx dy"` → 对应 `drawElementImage(el, dx, dy)`；`"dx dy dw dh"` → 4 参尺寸重载；9 参数模式（`sx sy sw sh dx dy` 与 `sx sy sw sh dx dy dw dh`）以 `hn-draw-src` 或完整参数表在 Phase 1 细化（先实现 2/4 参主路径，9 参随裁剪需求补）。
- 绘制顺序按 DOM 兄弟顺序；`display:none` 或无盒子的 `drawable` 不生成快照。
- 外部更新：agent 或 daemon 改 DOM/属性（`hx-*`、A2UI、`update`）→ 标脏对应子树 → 下一帧自动重画受影响快照并合成，**无需页面 JS**。

### 3.3 命中、焦点与 IME 几何同步（`updateElementGeometry` 的原生等价）

- 每次把快照放置到画布（2D）或网格表面（3D）时，引擎内部保存 `PlacedElement { node_id, local_box, screen_matrix, inverse_matrix }`。
- 鼠标事件落在画布上 → 用 `inverse_matrix` 把屏幕点反变换到子树局部 CSS px → 调用既有 `hit_at` 命中具体按钮/input/滚动容器 → 走标准焦点、点击、hx、表单状态机。
- 文本框获得焦点并开启 IME 时 → 用 `screen_matrix`（正矩阵）把光标局部矩形投影到屏幕坐标传给宿主，保证中文输入法候选窗跟随 2D 缩放或 3D 旋转的 HTML 输入框。
- 绘制缓存策略：按子树局部布局盒缓存快照位图，key 含内容/样式/布局版本与设备像素比；只有 `dirty_subtrees` 中的节点重跑 `style → layout → paint`，解决当前全页每帧 `compute_and_paint` 的扩展性瓶颈。

### 3.4 明确不做（边界纪律）

- **不内嵌页面 JS，不做 JS Canvas 2D API 绑定**（不实现 `getContext('2d').arc/fillText` 页面脚本接口，不执行 `onpaint` JS）。程序化图形（折线、波形、图表）优先用 HTML/CSS 表达并作为 `drawable` 子树合成；复杂 3D 用 `<hn-scene>`/`<hn-mesh>`。若确有轻量矢量路径需求，再单独立项声明式 `<hn-path>`，不在本 ADR 引入。
- **不承诺完整 CSS/浏览器功能对等**：CSS 以引擎支持矩阵为准；无障碍对齐桌面原生无障碍树（NSAccessibility 等，后置），不承诺网页翻译、Find-in-Page、浏览器插件集成。
- **Live2D/Cubism 不做**（闭源 Core 授权与 wasm 边界均不适合）；3D 标签统一为 `<hn-scene>`/`<hn-mesh>` 体系，不再兼容旧 `hn-three` 属性。
- **GPU 不直接绑定旧 `backend/neb3-wgpu` 的 `neb3.h` C ABI**：新引擎统一走 `hn:os/gpu` 命令缓冲契约（软光栅为规范 oracle，Metal/GPU 后端实现契约；未来是否复用 wgpu 作为 Metal/GL/Vulkan 的跨平台宿主实现，届时按同一 `hn:os/gpu` 契约评估）。

---


> **平台边界拍板（2026-12-25 用户明确指定）**：当前阶段**只适配 macOS 本平台宿主**，不在本设备做 Linux/Windows 具体平台适配（`hn_window_linux.c`、Lima 虚拟机与下载的 Linux 镜像已全部清理删除，`build.sh` 与 CI 回退）。框架核心是 **wasm 运行时 + WASI / 通用 `hn:os` 抽象层**：平台差异收敛在 `host/hn_window.h`（及 `hn_text` / `hn_os` 接口契约）这一通用抽象之后，非 macOS 使用通用 stub 保持抽象接口可编译验证；未来其他平台由维护者单独适配该抽象接口即可。

## 4. 分阶段落地与验收门禁

### Phase 0：地基求真（当前启动，约 1 周）

先修 2026-12-24 只读审查发现的地基硬伤（详表见 `docs/phase2-c99-switch.md` 更新记录）：
1. 门禁漏洞：`switch_gate.sh` 检查 `run_parity.sh` 退出码并拦截 `ERROR/SKIP`（消除“全崩也算 PASS”）；安全项改为实跑测试脚本；第 6b 改为真实平台探测逻辑而非裸写 `FAIL=1`。
2. 测试腐烂与副作用：HTTPS 测试证书每次重签且有效期 3650 天；parity 报告与字体 gate 截图支持输出到临时目录，门禁运行不再改写 git 跟踪文件。
3. 引擎基座：`theme.mbt` 乱码选择器修复；内置默认字体 `@default-*` 查找脱离 cwd（支持 `HN_ASSET_ROOT`、可执行文件相对路径回退，并减少字体加载缓冲重试次数）。
4. **本阶段刻意不顺手改默认权限开关**：`sys_base_mode` 改默认 deny 涉及大批现有无 `hn-system` 示例与探针的成对迁移，连同 Wasmtime ≥48.0.11 升级、host 侧强制 `hn-kv/clipboard/notify` 放到 Phase 1 权限收口任务，避免 Phase 0 半改状态。

**出口判据**：`bash spikes/verify_all.sh`（完整重建）0 failed；`switch_gate.sh` 中除 6b（Linux/Windows 真平台未实现）外其余项真实通过，且对等脚本退出码非 0 时门禁必 FAIL；门禁连跑两次后 `git status --porcelain` 干净；在 `/tmp` 下直接启动 `hn-host` 能加载内置默认 wasm 字体。

### Phase 1：2D HTML-in-Canvas + 日常交互/热更/安全闭环（约 3–4 周）

> **进度（2026-12-24）**：第 1 项最小切片已落地——`<canvas content="drawable">`、`drawable` 子树独立布局/快照、
> `hn-draw`（2/4/6/8 参重载）放置、基于子树签名（DOM/样式/局部交互态）的脏跟踪与快照复用（`dirty_subtrees` 等价机制）、
> 逆矩阵命中路由（画布内按钮 `hx` 可换入画布外目标，画布内 input 可聚焦键入）。
> 验证：native 单测（`engine/drawable`、`layout_subtree`/`hit_test_subtree`）+ `spikes/drawable/run_e2e.sh`（7/7，已纳入 `verify_all.sh`）。
> 未含：源窗口 6/8 参跨子树命中越界裁剪的精细处理（6/8 参绘制已实现，命中窗口范围已实现）、IME 中文输入。

1. `<canvas content="drawable">` + `drawable` 子树独立布局/快照 + `hn-draw` 2D/4 参放置 + `dirty_subtrees` 增量重绘 + 逆矩阵命中路由（**最小切片 ✅ 已落地，余下精细项见上注**）。
2. 输入与表单默认动作（**部分 ✅ 2026-12-24 已落地**）：
   - 已做：滚轮滚动容器（`EV_SCROLL` + `scroll_offsets` 布局后偏移、overflow `scroll/auto/hidden` 裁剪、反向偏移命中测试与滚动条绘制；`drawable` 快照内子树滚动同样支持）；Tab/Shift+Tab 焦点环（含 `summary`）；checkbox/radio 点击与 Space 切换（radio 同 `name` 组互斥）；`<summary>` 点击切换 `<details open>`（未展开时非 summary 子树不布局、不绘制、不参与焦点）；Enter 对聚焦 input/select/button 触发 `hx` 提交；daemon `event` 支持 `kind="key"`（`key_name` 支持 tab/enter/space/backspace/up/down）。验证：`demos/interaction.html` + `spikes/interaction/run_e2e.sh`（8/8，已纳入 `verify_all.sh`）。
   - 追加（2026-12-24）：**Unicode 码点光标编辑已落地**（`engine/text/editing.mbt` + 绘制态光标竖线）：`Left/Right/Home/End` 移动光标、`Backspace`/`Delete` 按完整 Unicode 码点删除（不破坏 emoji 代理对），鼠标点击输入框按局部 x 与文本度量估算光标落点；daemon `event` 的 `key_name` 补全 `left/right/home/end/delete`。同时修复 `host/hn_host.c` `json_field_str` **不支持 JSON `\uXXXX` 与 UTF-16 代理对解码**的 bug（此前 Python `json.dumps` 默认转义的中文/emoji 经 IPC 发送会变成 `u4f60` 乱码）。验证：`engine/text` native 单测 + `spikes/interaction/run_cursor_e2e.py`（7/7）。
   - 追加（2026-12-25）：**IME 组合态输入闭环已落地（代码级 + 协议/探针级验证）**——
     - guest：新增 `engine/cmd/engine/ime.mbt` 与事件 `EV_IME(12)`（`key=0` 更新组合预览、`key=1` insertText 提交、`key=2` unmarkText 结束组合）；`value` 属性只写入已上屏文本，绘制时在当前光标处拼接未上屏组合串、画下划线并把光标移到组合串末尾，placeholder 在组合中不干扰显示。支持 `hn:os` 与 IME 无关的确定性注入：daemon `event` `kind="ime"`（`value` 为组合文本，缺省仅预览，传 `"commit": true` 或 `"mode": 1` 提交）与 `--events` 脚本 `ime <text>` / `commit <text>` / `ime-end`。
     - host macOS 真窗：`hn_window_macos.c` 的 `HnWindowView` 实现 `NSTextInputClient` 接口（`interpretKeyEvents:` + `insertText:replacementRange:` / `setMarkedText:...` / `unmarkText` / `inputContext` / `hasMarkedText` / `markedRange` / `firstRectForCharacterRange:` 等），`keyDown:` 优先走输入法，未消费的组合/插入才回退普通按键。真窗启动/截图/关闭冒烟测试通过（rc=0）。
     - 验证：`spikes/interaction/run_ime_e2e.py`（7/7，已纳入 `verify_all.sh`）覆盖组合中不污染 `value`、预览帧生成、两次中文上屏拼接（`你好` → `你好，` → `你好，世界`）与脚本 IME 指令。
     - **光标锚点桥接（2026-12-25 补）**：新增导入 `hn:os/window caret_rect(x,y,w,h)`（窗口内容 CSS 像素坐标），引擎每次 `present` 后通过 `caret.mbt` 计算聚焦输入框光标屏幕位置——覆盖普通 2D 流（含滚动偏移）、`canvas content="drawable"` 缩放/放置变换（`PlacedBox.transform`）、以及 3D HTML 面板（正投影矩阵 `model * view_proj`）。host 存储并转发给 `hn_window_set_ime_caret`，AppKit `firstRectForCharacterRange:` 经 `convertRectToScreen:` 返回给系统输入法候选窗。验证：`spikes/interaction/run_caret_e2e.py`（10/10，从宿主 `stats` 确认收到正确坐标，已纳入 `verify_all.sh`）。
     - 诚实边界：真人切系统拼音输入法连续敲键选词的手感仍需真人实测（协议回调、状态机与候选窗锚点桥均已自动化验证）。
   - 未做：select 弹层点选（目前支持键盘上下切换）、textarea 多行视觉折行光标（多行文本按线性码点索引导航）、IME 光标精确锚点桥接。
3. **真热更与真窗可观测**（**✅ 2026-12-24 已落地**）：`update` 在同进程/同窗口内重解析换入（pid 与窗口句柄不变，按 `id`/`name` 保留 input/textarea/select 当前值与选中项，重执行 `hx-trigger="load"`，保留字体缓存并失效旧 DOM/画布快照缓存）；文件 mtime watcher 同样改为同进程热更；window 模式经 `--ipc` 走同一 stdin/stdout JSON-lines 管道并同时泵 AppKit 事件，`text/shot/event/dom/eval/dump` 在 window 与 headless 下同样可用；`reload_ack` 由 guest 重绘并 `present` 完成后回执，daemon 收到 ack 后才回复 `update`，保证后续读取一致。daemon `event` 新增 `text`（带 `value` 字段）合成输入，`event` op 的响应改为在 guest 排空该批事件后返回（后续 `eval/text/shot` 必见交互后状态）。顺带修复 `hn_host.c` `cb_app_publish_title` 中误释放未置空 `st->dom_values` 导致的 **double free 崩溃（SIGABRT）** 存量隐患。
   - 验证：`spikes/daemon/run_hotupdate.py`（18/18，覆盖 headless+window 键入值保留、pid 不变、新旧节点增删，已纳入 `verify_all.sh`）；`run_window.py` 更新为同进程预期（16/16）。
4. 权限与安全收口（**部分 ✅ 2026-12-24 已落地**）：
   - 已做：**host 层独立强制 manifest 权限**（host 直接从自身持有的页面 HTML 解析 `<meta name="hn-system|hn-kv|hn-clipboard|hn-notify">`，在 `cb_system_request` 入口先按 manifest 策略裁决——guest 即使通过 FFI 调 `set_policy("*")` 也无法放宽 manifest 的 `hn-kv=deny` / `hn-system` 限制；热更换页时 host 同步重载 manifest 策略）。验证：`spikes/security/run_host_policy_test.c`（已纳入 `verify_all.sh`）。
   - 追加（2026-12-25 权限收口）：**页面 `hn-system` 默认拒绝 + 真 `sys://open`/`sys://notify` 已落地**——
     - guest 引擎未声明 `<meta name="hn-system">` 时默认 `deny`（底层直接调 `hn:os` ABI 的独立测试模块仍由 host `--sys-policy` 外层策略控制）；host 强制执行已声明的 manifest 白名单、`hn-kv`/`hn-clipboard`/`hn-notify` 拦截以及 host CLI 基策略交集。
     - 修复了 host `sys_route_match` 白名单边界漏掉 `'?'` 导致 `sys://host?a=1` 这类带 query 的白名单请求被拒的问题；host manifest 匹配同样支持 `'?'`。
     - `sys://open` 与 `sys://notify` 改为真实 macOS 实现：`sys://open` 仅放行 `https://`/`http://`/`mailto:`/`file://` 协议，`fork+execl("/usr/bin/open")` 无 shell 拼接（非法协议如 `javascript:` 一律拒绝）；`sys://notify` 通过 `fork+execl("osascript")` 发系统通知（转义反斜杠/引号）。`run_guest` 设置 `SIGCHLD=SIG_IGN` 自动回收子进程防僵尸。提供 `HN_GUI_DRYRUN=1` 测试模式避免 CI 弹窗/弹通知。
     - 成对迁移：仓库内 20 个实际调用 `sys://` 的示例/demos 页面补上了精确最小权限白名单 meta，A2UI 文档模板声明 `hn-system="action"`，`net`/`policy` 测试页同步修正；`run_policy.py` 扩展至 6 项（含未声明默认拒绝与 `open` 非法协议拒绝）。
     - 验证：`verify_all.sh` 0 failed，`switch_gate.sh` 除 6b 外全过；真机非 dry-run `sys://notify` 冒烟发送成功。
   - 追加（2026-12-25 沙箱限额）：**线性内存上限与执行超时中断已落地**（`hn_host.c` `store_limiter` + Wasmtime epoch interruption）。
     - **线性内存上限**：默认 **512 MiB** 开启（`wasmtime_store_limiter` 在 `memory.grow` 时检查，正常运行零开销，不影响 60fps 光栅）；可用 `--max-memory-mb N` 或 `HN_MAX_MEMORY_MB` 覆盖（0 关闭）。
     - **执行超时中断（epoch interruption）**：提供 `--exec-budget-ms N` / `HN_EXEC_BUDGET_MS` 开启；启用时后台每 50ms 推进 epoch，guest 每次回调 host（事件/时间/present）都会刷新 deadline，因此只惩罚“纯 wasm 死循环不返回 host 超过 N ms”的失控模块，不误杀等待用户输入或定时轮询的正常交互应用。**默认关闭**（因 Wasmtime epoch 插桩给光栅循环带来约 2.5x 指令开销，默认开启会把 paint 从 12ms 拉到 32ms）。
     - 验证：`spikes/security/run_sandbox_limits.py`（6/6，已纳入 `verify_all.sh` 与 `switch_gate` 第 7 条）用手搓 WASM 二进制模块实测死循环 `trap: interrupt`、64MB 限额拦 320MiB 炸弹、默认 512MB 限额拦 640MiB 炸弹、1024MB 放行 320MiB、以及 1500ms epoch 预算下 7 秒空闲轮询不误杀。
   - 未做：本机 Homebrew Wasmtime 升级至 ≥48.0.11（当前 Homebrew 安装版为 48.0.2；避免测试期触发 Homebrew 联网升级改动开发环境；另尝试直接下载 GitHub release v48.0.11 官方包到 `/tmp` 独立目录，90s 仅下载 1.8MB/13MB 超时未获取，留待网络顺畅窗口升级）。CI Linux job 已使用官方 48.0.11 C API 包。
   - **出口判据**：软光栅下，一张可输入中文、可滚动、含表单控件的 HTML 卡片经 `hn-draw` 放置/缩放后，点击命中、输入、IME 候选位置与 hx 更新全部正确；`update` 前后窗口 pid 不变且未改动子树值/焦点保留；`hn-kv` 未授权请求在 host 层被拒；新增 `canvas_drawable_probe` 钉住脏跟踪只重绘变更子树。

### Phase 2：3D HTML 活纹理 + GPU 命令缓冲（约 4–6 周）

> **进度（2026-12-24）**：第 1 项的软件光栅首切片已落地——`<hn-mesh geo="plane" hn-tex="#id">` 将任意 DOM 子树渲染为带签名缓存的 3D 平面活纹理（支持 `rotate`/`position`/`camera`/`fov`/`plane-w`/`plane-h`/`tex-width`/`tex-height`）；被 `hn-tex` 引用的源子树自动脱离普通 2D 流不再重复绘制；3D 命中采用**相机射线与平面精确求交**后映射回 DOM 快照像素坐标走 `hit_test_subtree`（旋转 20° 的 3D 面板上点击输入框、键入文字、点击按钮触发 `hx` 更新面板外 DOM 全部通过）；另提供子元素 `hn-probe` 标记自动输出其 3D 投影屏幕坐标用于正反变换一致性探针（`spikes/html3d/run_e2e.sh` 6/6）。
> 追加进度（2026-12-24）：**`<hn-scene>` 多网格混排与几何遮挡命中已落地**——场景内可同时混排普通几何体（`box/sphere/cylinder/plane/OBJ`）与多个 `<hn-mesh hn-tex="#id">` HTML 面板（各自 `position`/`rotate`/`plane-w`），共享同一相机与深度缓冲；点击命中用 **Möller–Trumbore 全场景三角形射线求交**找最近交点，仅当最近命中为 HTML 面板时才换算 UV 派发 DOM 事件（前方球体遮挡后面板的按钮时点击不会穿透；未遮挡的另一块面板正常命中）。验证：`demos/scene3d/multi.html` + `demos/scene3d/multi-occlude.html` + `spikes/html3d/run_multi_e2e.sh`（6/6）。触发条件：`<hn-scene>` 含 ≥2 个 `<hn-mesh>` 或含 `hn-tex` 子节点时进入多网格渲染器（保持原单 mesh demo 渲染路径不变）。
> 未含：3D HTML 面板上的 IME 候选窗正矩阵跟随、纹理 dirty 子矩形上传（当前按整幅快照缓存更新，GPU 化时一并做）。

1. `<hn-mesh hn-tex="#id">` 绑定 `drawable` 快照活纹理；3D 投影正逆矩阵命中与 IME 光标跟随；DOM 局部变更按 dirty 区域更新纹理（**软件光栅与射线命中首切片 ✅，余 IME/GPU 上传见上注**）。
2. `hn:os/gpu` 2D/3D 命令缓冲与 macOS Metal 后端（软光栅逐像素容差对账 + 自动回退）；消除每帧全屏 RGBA 拷贝与 `.tilt-card` 硬编码特判；`flex-shrink` 与 `min/max` 尺寸约束接入布局（**✅ 2026-12-25 已完成**：实现标准 `flex-shrink` 权重分配 `apply_flex_shrink`（权重 = shrink × 当前尺寸，支持触达 `min-width/min-height` 下限冻结后迭代重分配，row 与 column 方向接入），并把 `min_width/min_height/max_width/max_height` 正式接入 `StyleView`、`box_w_of/box_h_of`、`layout_node` 与 `lay_constrained`；`flex-grow` 同步支持 `max-width/max-height` 上限冻结与余量重分配。配 native 单测（权重比、`flex-shrink:0`、min-width 触限冻结重分配、max-width 增长上限重分配）全过，全量回归 0 failed）。
3. 窗口形态（**已完成收口，2026-12-25**）：
   - `hn-surface=popup|layer`：AppKit `NSPanel`（`NSWindowStyleMaskNonactivatingPanel`、`becomesKeyOnlyIfNeeded`、`floatingPanel`），`orderFrontRegardless` 展示不抢前台焦点（探针 12/12）。
   - `hn-presence=ghost|app` 与 Dock 策略：`ghost`（及 `popup`/`layer` 缺省）保持 `Accessory`（不进 Dock/Cmd+Tab）；`hn-presence="app"` 或 `hn-surface="window"`（无 ghost 覆盖）设 `Regular`（驻留 Dock），4 矩阵探针通过。
   - 几何记忆：位置落盘 `~/.html-native/geometry/` 跨进程恢复（只记位置，尺寸保持固定视口缓冲；优先级 `HN_WINDOW_POS` / 显式 `@x,y` / 记忆文件 / 居中），探针 7/7。
   - 进场过渡 `hn-reveal`：非 `none` 时平台淡入（`HN_REVEAL_MS` 默认 480ms，`HN_REVEAL` 环境变量覆盖），`hn-reveal="none"` 硬出现（探针 8/8）。**诚实边界**：透明窗专属 `paint` 对角画刷铺色遮罩暂未移植（透明窗按平台淡入处理）；`hn-spaces` 未实现。
   - **出口判据（进展）**：多 HTML 面板与旋转/变换后的鼠标点击（含遮挡不穿透）、输入聚焦已验证；**完整帧 P95 ≤16.67ms 已于 2026-12-25 在 2000 卡真实交互全帧门禁实测达成（P50 ~13ms、P95 14–16ms，门禁收紧至 ≤25ms）**；IME 在 3D 旋转面板内的光标锚点投影已接入（`project_point`），GPU 命令缓冲 Metal 后端仍为后续渲染通路优化项（当前软光栅已满足该全帧指标）。

> **Phase 3 进展（2026-12-25）：A2UI v0.9.1 最小进料闭环已落地**
> - **协议口径**：按官方 **v0.9.1 生产版**实现（`version: "v0.9"` 或 `"v0.9.1"`；信封四消息 `createSurface` / `updateComponents` / `updateDataModel` / `deleteSurface`；绑定语法 `{"path": "/..."}`），纠正了旧 `roadmap.md` §8 早期草案里的 `surfaceUpdate` 写法。
> - **分层与边界**：A2UI 状态机与目录编译放在独立适配层 `spikes/a2ui/a2ui_adapter.py`（不进入 C99/host 内核、不执行 agent 代码、全部字符串 HTML 转义），编译为受信 HTML/CSS 后通过 daemon 新增的 `a2ui` socket op（支持单条或 `messages` 批量流）下发，换页复用**同进程热更**（`update` 新增 `preserve_values` 参数：A2UI 以 dataModel 为权威状态传 `false`；普通 HTML 热更默认 `true` 保留用户输入）。
> - **支持组件**：`Text`（`variant` 含 h1/h2/caption）、`Row`、`Column`、`Card`、`Button`（`variant` primary/secondary、`action.event`）、`TextField`（`label`、`value` path 绑定）、`CheckBox`、`Divider`、`Image`（过滤 `javascript:` 等危险 scheme）、`List`（静态或模板列表 `children: {path, componentId}`）。**未注册组件显示显式紫色虚线占位卡并记录 diagnostics**（不静默丢弃），从 `root` 按邻接表可达才挂载。
> - **action 回传**：按钮点击走引擎原生 `hx-get="sys://action?name=...&source=..." hx-target="#__a2ui_sink"` → host 侧内置 `sys://action` 内存队列（不落盘、不执行脚本）→ daemon `a2ui_poll` op 经 `a2ui_drain` 收集 → 格式化为官方 v0.9.1 `{"version":"v0.9","action":{name, surfaceId, sourceComponentId, timestamp, context}}` 返回给 agent；`context` 中 `{"path": ...}` 解析时**会读取 TextField 当前的实时 DOM value**，保证 agent 收到用户点击瞬间输入框里的最新值。
> - **验证**：`spikes/a2ui/run_a2ui_e2e.py`（18/18，已纳入 `verify_all.sh`）覆盖官方格式、路径绑定更新与 pid 不变、action context 混合解析数据路径与实时输入、`script` 注入被转义为字面文本、未注册组件占位、错误版本/多 key 信封显式拒绝、`deleteSurface` 清理。
> 追加（2026-12-25）：**Basic Catalog 全 18 组件覆盖 + 双向 dataModel 同步已落地**（按官方 `catalogs/basic/v0_9_1/catalog.json` 核对字段）：
> - 新增/修正：`CheckBox` 改用官方布尔属性 **`value`**；`TextField` 支持 `variant`（`shortText`/`longText`→`<textarea>`、`obscured`→`password`、`number`）；`Tabs` 与 `Modal` 采用**纯 CSS 兄弟选择器（`~`）+ radio/checkbox 状态驱动**，无页面 JS 即可切换标签页与开关 Modal（`<label for>` 原生激活关联控件）；`ChoicePicker` 支持单选（radio）/多选（checkbox）与字符串数组绑定；`Slider` 用 `<input type="range">` 并补了轨道/滑块绘制；`DateTimeInput`、`Icon`、`Video`、`AudioPlayer` 完成声明式映射或占位。
> - 双向同步：daemon 新增 `a2ui_sync` op，把当前控件值写回 `dataModel`；按钮 action 的 `context` 自动基于同步后的模型解析，并修复了 `False`/`0` 被 Python `or ""` 误转空串的问题，同时修掉了包装 div 与内部 input 重复 DOM id 的问题。
> - 引擎配套增量：`<label for>` 点击激活；daemon `event` 支持 `kind="input"|"change"` 注入控件值（`EV_INPUT_SET(13)`）；`eval` 支持 `.checked`，`.value` 按 tab 分隔列正确读取（空值不串行）。
> - 验证：`spikes/a2ui/run_a2ui_catalog_e2e.py`（14/14，已纳入 `verify_all.sh`）。
> 追加（2026-12-25）：**A2UI `checks` 客户端校验规则、官方 `functions` 函数库与 `openUrl` action 已落地**（按官方 `common_types.json` `CheckRule`/`Checkable` 与 `catalog.json` 核对 schema）：
> - `checks: [{condition: DynamicBoolean, message: string}]`：`condition` 支持字面布尔、`{"path": ...}` 绑定与 `{"call": ..., "args": ...}` 嵌套函数调用。
> - **官方 14 个 Basic Catalog 函数全部实现**：`required`、`regex`、`length`、`numeric`、`email`（返回布尔校验），`and`/`or`/`not`（逻辑组合），`formatString`（`${...}` 插值）、`formatNumber`、`formatCurrency`、`formatDate`、`pluralize`（字符串格式化），以及 `openUrl`（`Button` 的 `action.functionCall` 编译为受 `hn-system` 白名单约束的 `sys://open` 本地打开链接）；未知函数在布尔校验上下文安全失败（返回 False）。
> - **Button `checks` 门控**：点击带 `checks` 的按钮时，先把界面实时输入值同步进 `dataModel` 再求值；全部通过才把官方 `action` 回传给 agent；任一失败则**拦截不回传 action**，并把失败规则的 `message` 渲染到界面错误提示区（`#a2_<cid>_err`）且不丢失已输入内容，通过后自动清除错误提示。
> - **输入组件 `checks` 校验**：daemon 新增 `a2ui_validate` op，评估所有带 `checks` 的组件并更新界面错误提示，返回 `{ok, valid, errors: {cid: [messages]}}`。
> - 验证：`spikes/a2ui/run_a2ui_checks_e2e.py`（19/19，已纳入 `verify_all.sh`）。`openUrl` 的点击实测跳转依赖 host `sys://open`（此前已在 macOS 真机验证；dry-run 下可安全测试）。
> - 未含：`sendDataModel` 元数据附挂、TCP/A2A 传输网关、Modal 独立原生窗口浮层。`preserve_values` 透传已完成。`preserve_values` 透传已完成。

### Phase 3：A2UI 进料、富媒体补充与跨平台分发（持续）

1. A2UI v0.9.1 `a2ui` socket op + 受信组件目录（模板产出 `drawable` 片段）+ action 回传；补 `hn-md` Markdown 直染与 JPEG 解码；按需评审声明式 `<hn-path>`。
2. Linux（X11 优先）/ Windows（Win32 优先）真窗口与输入/剪贴板/网络薄宿主实现，HiDPI 像素比支持，`switch_gate` 6b 三平台真窗矩阵通过。
3. 自包含分发包（单一 `hn` CLI + 静态/自包含 host + 随包或内嵌 wasm 引擎与字体，消除 Homebrew 绝对路径 dylib 依赖）与 GitHub Actions CI（`.github/workflows/moonbit-engine.yml`：macOS 全量 `verify_all` + `switch_gate` + bundle artifact；Linux stub host + 无头套件）**已落地（2026-12-29 CI 全绿）**；`.hnapp` 完整还原仍待做。
