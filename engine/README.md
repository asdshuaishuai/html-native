# engine/ — MoonBit/wasm 引擎（v0.5 重写）

> 分支：`feat/moonbit-wasm-engine`；方案：`docs/migration-moonbit-wasi.md`（v0.5）。
> 目标形态：`moon build --target wasm --release` → wasm32-wasi 命令模块（`_start`），由 `host/` 的 Wasmtime 薄宿主加载；OS 交互走 WASI P1 + `hn:os` 自定义导入。

## 包布局（约定，避免并行冲突）

| 目录 | 所有者 | 职责 |
|---|---|---|
| `dom/` | parser-core | 文档/元素/文本/属性 DOM 树与遍历（引擎自用） |
| `html/` | parser-core | HTML 超集解析：tokenizer / tree builder / 实体 / 容错 / `<include>` / hn 扩展 |
| `css/` | parser-core | CSS tokenizer / 规则 / 选择器 / 级联 / 变量 / 媒体查询 |
| `style/` | parser-core | 计算样式与 hn 扩展值（transform/3D/变量） |
| `layout/` | lead / parser-core | 盒模型 / block / flex / inline / absolute / 滚动 |
| `render/` | render-3d | 软光栅、图片、2D display list、文本占位；3D 光栅（深度/插值/纹理/光照） |
| `scene/` | render-3d | 3D 数学、相机、场景图、内置几何/OBJ、网格/伪 3D 组件渲染 |
| `cmd/engine/` | lead | 入口 `_start`、`hn:os` FFI、装载管线、事件循环、present |
| `host/` | host-spike | 薄宿主：Wasmtime C API + `hn:os` 实现 + PNG/窗口；MoonBit native 包装 |
| `demos/pseudo3d/` | lead / pseudo3d | 伪 3D 组件演示页、资产、截图、基准 |

## `hn:os` ABI v0.2（Phase 0 兼容；M1 窗口/输入增量）

> v0.2 是 **additive**：Phase 0 的 `hn:os/event poll` 与其余导入保持不动；新 guest 优先使用 `event.next`。
> 窗口/事件只在 host 以 `--window` / `--events` 启动时进入交互模式；否则 `app.interactive` 返回 0、`window.open` 返回 -1。

模块名/字段名即 wasm import `module` / `name`；MoonBit 侧用 `fn f(...) = "hn:os/xxx" "name"` + `#unsafe_skip_stub_check`，数组参数加 `#borrow(...)` 传线性内存地址。

| import | 签名（wasm） | 说明 |
|---|---|---|
| `hn:os/app` `page` | `(out_ptr: i32, out_cap: i32) -> i32` | 把当前页面 HTML 字节拷入 guest 缓冲，返回长度；负值=错误 |
| `hn:os/app` `asset` | `(name_ptr: i32, name_len: i32, out_ptr: i32, out_cap: i32) -> i32` | 读应用资源（相对 app 根），返回长度；负值=错误 |
| `hn:os/app` `width` | `() -> i32` | 视口宽（host `--width`，默认 960） |
| `hn:os/app` `height` | `() -> i32` | 视口高（host `--height`，默认 600） |
| `hn:os/diag` `log` | `(ptr: i32, len: i32) -> ()` | UTF-8 诊断输出到 stderr |
| `hn:os/frame` `present` | `(width: i32, height: i32, rgba_ptr: i32, rgba_len: i32) -> i32` | 提交 RGBA8 帧（非预乘）；host 写 PNG/上屏；0=成功 |
| `hn:os/time` `now_ms` | `() -> i64` | 单调毫秒（基准/动画） |
| `hn:os/event` `poll` | `(timeout_ms: i32) -> i32` | 0=无事件/超时；1=close/quit；后续扩展 input 事件 |

### v0.2 增量（M1）

| import | 签名（wasm） | 说明 |
|---|---|---|
| `hn:os/app` `interactive` | `() -> i32` | 1 = 进入事件循环（`--window` 或 `--events`）；0 = one-shot / bench |
| `hn:os/window` `open` | `(title_ptr, title_len, w, h, flags, x, y) -> i32` | 0 成功；-1 无窗口能力（headless）；-2 失败。x/y=-32768 表示自动居中 |
| `hn:os/window` `set_title` | `(ptr, len) -> ()` | 运行期改标题 |
| `hn:os/window` `set_click_through` | `(on: i32) -> ()` | 运行期鼠标穿透 |
| `hn:os/window` `cursor` | `(kind: i32) -> ()` | 0 default / 1 pointer / 2 text |
| `hn:os/window` `close` | `() -> ()` | 关闭窗口（退出由 `event.next` 返回 -1 收口） |
| `hn:os/event` `next` | `(out_ptr, out_cap, timeout_ms) -> i32` | >0 = 写入字节数；0 = 超时；-1 = 退出（关窗/脚本结束/预算耗尽）；-2 = 错误 |

**窗口 flags**：`0x1` frameless、`0x2` transparent、`0x4` click-through、`0x8` always-on-top、`0x10` no-shadow、`0x20` draggable。

**`event.next` 事件包（小端）**：32 字节头 + `text_len` 字节 UTF-8 文本：

| offset | 类型 | 字段 | 说明 |
|---|---|---|---|
| 0 | i32 | kind | 1=move, 2=down, 3=up, 4=scroll, 5=key-down, 6=key-up, 7=text, 8=focus-in, 9=focus-out（10=resize 预留） |
| 4 | f32 | x | 内容区 CSS px，左上原点 |
| 8 | f32 | y | 同上，y 向下 |
| 12 | f32 | dx | scroll：正=右（像素） |
| 16 | f32 | dy | scroll：正=下（像素） |
| 20 | i32 | key | down/up：按钮 0=左/1=中/2=右；key-down/up：沿用 `platform/hn_platform.h` 的 `hnp_key` 数值 |
| 24 | i32 | mods | 沿用 `HN_MOD_*`：1 shift、2 ctrl、4 alt、8 meta |
| 28 | i32 | text_len | 后随 UTF-8 文本字节数（move/down/up/scroll 为 0） |
| 32 | u8[] | text | `text_len` 字节 |

> host 侧事件队列上限 256；`out_cap` 至少 512 供 guest 使用；`text_len` 超限时截断并回写实际长度。
> 坐标约定：内容区 CSS px，y 向下；host 负责把 Cocoa 的下原点/Retina 坐标换算到该口径。
> 退出：关窗、`--events` 脚本耗尽、`--timeout-ms` 预算耗尽由 `event.next` 返回 -1；guest 结束循环后正常退出。

**manifest → 窗口**：`hn-window`（`WxH` / `WxH@x,y`，manifest 优先于 CLI `--width/--height`）、`hn-title`、`hn-frameless`（默认 1）、`hn-transparent`、`hn-draggable`、`hn-click-through`、`hn-level`（floating→always-on-top；desktop 降级）、`hn-shadow="false"`→no-shadow。`window.open` 成功后 `app.width/height` 返回实际窗口内容尺寸，`frame.present` 按该尺寸校验。

**CLI**：`--window`（真窗）；`--events <file>`（合成事件脚本，可单独或与 `--window` 组合；一行一条：`move x y` / `down x y` / `up x y` / `scroll dx dy x y` / `key down|up <key> [mods]` / `wait ms` / `close`；`#` 注释）；`--out` 在窗口/事件模式保存最后帧；`--frames` 在交互模式下限制 present 次数（默认不限）；`--timeout-ms` 仍为硬预算。

## `hn:os` ABI v0.3（M2 文本服务；additive）

> 目标：Phase 1 用宿主文本服务过渡（CJK/系统字体/基础 shaping），保留 `TextShaper` 接口，M4 可换纯 wasm 实现。
> 所有函数：返回 `>0` 字节数；`-1` 不支持/不可用；`-2` 参数或缓冲非法；`-3` 内部错误。
> 文本输入/输出均为 UTF-8；尺寸单位 `q8` = 像素 × 256（`i32` 向下取整）。

| import | 签名（wasm） | 说明 |
|---|---|---|
| `hn:os/text` `available` | `() -> i32` | 1 = 宿主文本服务可用（此时引擎优先用它；0 时退回位图 ASCII） |
| `hn:os/text` `shape` | `(text_ptr, text_len, family_ptr, family_len, size_q8, weight, italic, out_ptr, out_cap) -> i32` | 单行 shaping + 度量；输出见下 |
| `hn:os/text` `raster_glyph` | `(font_id, glyph_id, size_q8, out_ptr, out_cap) -> i32` | 栅格化一个 glyph 为 alpha 覆盖位图；输出见下 |
| `hn:os/app` `sidecar_css` | `(out_ptr, out_cap) -> i32` | 若 `--page <path>` 同目录存在同名 `<stem>.css`，返回完整长度并拷贝前缀（同 `page`）；不存在/`--html` 模式返回 `-1`；缓冲非法 -4。用于对齐 C99 `hncore render` 的同名 CSS 约定。 |

**`shape` 输出（小端）**：

| 字节 | 类型 | 字段 |
|---|---|---|
| 0 | i32 | `glyph_count` |
| 4 | i32 | `ascent_q8`（基线上方，≥0） |
| 8 | i32 | `descent_q8`（基线下方，≥0） |
| 12 | i32 | `line_gap_q8` |
| 16 | i32 | `total_advance_q8` |
| 20 | i32 | `flags`（保留=0） |
| 24 | i32 | `reserved` |
| 28 | i32 | `reserved` |
| 32 | glyph[glyph_count] | 每项 24 字节（下表） |

每个 glyph 记录 24 字节：`glyph_id:i32, font_id:i32, advance_q8:i32, x_offset_q8:i32, y_offset_q8:i32, cluster:i32`。
- `font_id` 为宿主字体句柄（同一 family/weight/italic/size 的 glyph 共享；用于 `raster_glyph`）；fallback 时不同 glyph 可有不同 `font_id`。
- `advance_q8` 为笔前进量（正）；`x_offset/y_offset` 先按 0 处理（M2 不做复杂上下标/竖排；宿主可给非 0，引擎忽略或作为偏移）。
- `cluster` 为 UTF-8 字节起点（M2 可填 0；后续用于光标/命中）。
- `out_cap` 至少 `32 + (utf8_bytes + 1) * 24`；不足返回 `-2`。

**`raster_glyph` 输出（小端）**：

| 字节 | 类型 | 字段 |
|---|---|---|
| 0 | i32 | `width`（0 表示空白 glyph，如空格/newline） |
| 4 | i32 | `height` |
| 8 | i32 | `bearing_x`（笔原点到位图左缘，px，可负） |
| 12 | i32 | `bearing_y`（基线到位图顶，px，**上方为正**） |
| 16 | u8[width*height] | alpha 覆盖（0..255，行主序，无 padding） |

引擎绘制位置：`x = pen_x + bearing_x`，`y = baseline_y - bearing_y`；笔前进 `pen_x += advance_q8/256`。
空白 glyph 返回 16 字节头（width=height=0）。`out_cap` 至少 `16 + width*height`；不足返回 `-2`。

**宿主实现（M2）**：macOS CoreText（`CTLineCreateWithAttributedString` 自动 fallback；`CTFontDrawGlyphs` 到 8-bit gray context）；`host/hn_text.h` + `host/hn_text_macos.c` + `host/hn_text_stub.c`；`host/build.sh` 链接 `-framework CoreText -framework CoreFoundation`（加上已有 Cocoa/QuartzCore/CoreGraphics）；MoonBit native host 的 shim/moon.pkg 同步。字体匹配：`monospace/ui-monospace/Menlo`、`sans-serif/system-ui`、`serif`、其它 family 名；`weight` 100..900、`italic` 0/1。M2 只承诺单行 LTR/常见 CJK/拉丁；BiDi/竖排/复杂脚本后置。

**引擎策略**：`available` 为 1 时文本走 host shaper + glyph 缓存（`(font_id,glyph_id,size_q8)`）；为 0 或 `shape` 返回 -1 时回退 `cmd/engine/text.mbt` 的 8×12 位图（ASCII）。`host` 未实现 `hn:os/text` 时旧 host 无法实例化新引擎（同 ABI 版本一起升级）。

## `hn:os` ABI v0.4（M3 网络 / 系统桥；additive）

> 目标：`sys://` 本地能力（host 侧 HTML 片段，对齐 C99 `rt/hn_sys.c` 口径）+ 原始 TCP 网络（wasm 内 HTTP/1.1 客户端）。M3 首版为同步请求（`connect/read/write` 阻塞；引擎在 hx 触发时同步 fetch）；异步事件循环留 M4。

| import | 签名（wasm） | 说明 |
|---|---|---|
| `hn:os/app` `publish_values` | `(ptr, len) -> i32` | 引擎发布表单值快照（id\tvalue；daemon `eval .value`；≤256KiB） |
| `hn:os/app` `publish_title` | `(ptr, len) -> i32` | 引擎发布文档标题（daemon `eval document.title`；≤4KiB） |
| `hn:os/app` `publish_text` | `(ptr, len) -> i32` | 引擎发布 DOM 文本快照（首行 `body\t...`，随后每个带 id 元素 `id\ttext`；供 daemon `text` op；≤256KiB） |
| `hn:os/app` `publish_dom` | `(ptr, len) -> i32` | 引擎发布 DOM 轮廓（每行 `tag#id`，无 id 仅 tag；≤1000 元素；供 daemon `dom` op） |
| `hn:os/system` `set_policy_token` | `(spec_ptr, spec_len, token_ptr, token_len) -> i32` | 带能力令牌的 `set_policy`（host `--sys-policy-token` 校验；manifest `hn-system-token`） |
| `hn:os/system` `set_policy` | `(routes_ptr, routes_len) -> i32` | 设置 host 侧 sys:// 策略：`*` 全允许、`deny`/`none` 全拒、逗号路由前缀白名单；host 默认 deny all；返回 0/-2/-4 |
| `hn:os/system` `request` | `(url_ptr, url_len, body_ptr, body_len, out_ptr, out_cap) -> i32` | 处理 `sys://<route>`，返回 HTML 片段字节数（同 page 语义：完整长度 + 拷贝 min(cap,len)）；`-1` 未知路由/不支持、`-2` 参数非法、`-4` 缓冲非法 |
| `hn:os/net` `connect` | `(host_ptr, host_len, port) -> i32` | 成功返回 fd>0；`-1` 失败/超时、`-2` 参数非法、`-3` 被 allowlist 拒绝 |
| `hn:os/net` `tls_connect` | `(host_ptr, host_len, port) -> fd` | TCP + TLS（OpenSSL；默认校验证书/hostname；host `--tls-insecure` 测试用） |
| `hn:os/net` `gunzip` | `(in_ptr, in_len, out_ptr, out_cap) -> i32` | zlib 解压 gzip 响应（`Content-Encoding: gzip`；≤4MiB；负值失败） |
| `hn:os/net` `read_nb` | `(fd, out_ptr, out_cap) -> i32` | 非阻塞读（poll 0ms；0=暂无数据，-5=EOF，>0 字节，-1 错误；TLS 走 SSL_read） |
| `hn:os/net` `read` | `(fd, out_ptr, out_cap) -> i32` | 读若干字节；`0` = EOF；`-1` 错误（含超时/已关闭） |
| `hn:os/net` `write` | `(fd, ptr, len) -> i32` | 写若干字节（可部分）；`-1` 错误 |
| `hn:os/net` `close` | `(fd) -> ()` | 关闭 fd（幂等） |

- **sys:// 路由（M3 首版）**：`host`、`uptime`、`cpu`、`memory`/`mem`、`disk`、`battery`/`power`、`info`、`store/get?key=`、`store/set?key=&value=`（或 form body）、`store/count`（返回 `<span>1</span>`，同 C99）、`clipboard/get`、`clipboard/set?value=`、`open?url=`、`notify?text=`。HTML 片段尽量与 `rt/hn_sys.c` 一致（`#store-value`、`#clip` 等）；`store` 为进程内 key-value（M3 首版不落盘；持久化留 M4）。
- **网络 allowlist**：host 仅允许 `--allow-host <h1,h2>` / 环境 `HN_ALLOW_HOST` 列出的主机（`*` 允许全部；空 = 全部拒绝）；`connect` 在 DNS/连接前校验；`https://` 在本期直接拒绝（TLS 留 M4）。
- **默认能力**：`sys://` 作为本地可信路由默认允许（对齐 C99 示例）；外部网络必须显式 allowlist。完整 manifest 权限模型（`hn-net`/`hn-system`/`hn-kv`/`hn-clipboard`）与 daemon/CLI 入口留 M3 后半/M4，接口保持 additive。
- **HTTP 客户端（引擎内）**：`http://host[:port]/path`；`GET/POST`；`Content-Length` + `Connection: close`；M3 首版不做 keep-alive/chunked/HTTPS/重定向（重定向与 chunked 视时间补；响应上限 10MB、总超时 10s）。

> 约定：`FixedArray[Byte]` 经 `#borrow` 传入 host 时是 guest 线性内存偏移（i32）；host 通过 `wasmtime_caller_export_get(caller, "memory", 6, ...)` 取内存基址读写。**不要**在 guest 用 `@env`/core async（moonrun 专用导入）；`println` 在 wasm executable 下走 `wasi_snapshot_preview1.fd_write`（可用，但诊断统一走 `hn:os/diag.log`；wasm-gc 才走 spectest）。
>
> 缓冲语义：`page`/`asset` 返回完整长度；`out_cap` 不足时只拷贝前 `out_cap` 字节（返回完整长度供 guest 扩容重试）。错误码：`-1` 不存在、`-2` 路径越界/非法、`-3` IO 错误。`frame.present` 校验 `rgba_len == width * height * 4`，成功返回 0。

## HTML-in-Canvas（`content="drawable"`，Phase 1 首切片已落地）

按 Chrome 157 转正口径实现**无页面 JS**的声明式 HTML-in-Canvas（架构见 [docs/adr-002-html-in-canvas.md](../docs/adr-002-html-in-canvas.md)）：

```html
<canvas id="stage" content="drawable" width="680" height="420">
  <div id="card" drawable hn-draw="16 16" style="width:280px;padding:14px">
    <input id="q" placeholder="画布内输入" />
    <button hx-get="sys://host" hx-target="#outOuter">按钮</button>
  </div>
</canvas>
```

- **语法**：`<canvas content="drawable">`（开启，旧 `layoutsubtree` 不采用）+ 直接子元素 `drawable` 属性；`hn-draw` 声明放置参数，对应 `drawElementImage` 重载（`dx dy`、`dx dy dw dh`、`sx sy sw sh dx dy`、`sx sy sw sh dx dy dw dh`；缺省为 `0 0`）。
- **行为**：`drawable` 子树脱离普通文档流独立布局/绘制为离屏快照（忽略根自身 CSS transform、裁剪到目标矩形）；由引擎内部根据子树 DOM/属性/文本/计算样式与局部 hover/active/focus 计算签名（对应 `PaintEvent.changedElements`），签名未变的子树跨帧复用快照，画布外普通页面重绘不影响它们。
- **命中与交互**：鼠标事件经放置变换的逆矩阵映射回子树局部坐标，走既有 `hit_test` → 真实 DOM 节点，因此画布内 `:hover/:focus`、input 聚焦键入、hx 点击请求（包括 `hx-target` 指向画布外元素）均直接可用。
- **演示与验证**：`demos/html-in-canvas/demo.html`；探针 `bash spikes/drawable/run_e2e.sh`（7 断言，已纳入 `spikes/verify_all.sh`）。
- **当前切片未含（后续 Phase 1 子项）**：滚轮滚动子树、select 弹层在画布内的层叠投影、3D `<hn-mesh hn-tex="#id">` 活纹理与 `updateElementGeometry`（Phase 2）。注意：`drawable` 子树在源 DOM 中位于 `<canvas>` 下，文本排版按 canvas 尺寸作为 vw/vh 上下文。

## `hn-presence` 与进场淡入 `hn-reveal`（2026-12-25）

- **`hn-presence="ghost"|"app"`**：`ghost`（`popup`/`layer` 的缺省值）保持 `Accessory` 激活策略（不进 Dock 与 Cmd+Tab）；显式 `"app"` 或 `hn-surface="window"`（未用 `ghost` 覆盖）设为 `Regular` 策略（驻留 Dock）。`stats` 返回 `dock_policy`（0=Dock / 1=无 Dock）与 `win_alpha`（当前窗口不透明度 0–100）。
- **`hn-reveal`**：非 `none` 时新窗以 smoothstep 缓动做 `HN_REVEAL_MS`（默认 480ms）平台淡入；`<meta name="hn-reveal" content="none">`（或环境变量 `HN_REVEAL=none`）立即全不透明出现。注意：透明窗专属的 `paint` 画刷遮罩暂未移植（透明窗同样走平台淡入或 `none`）。
- 验证：`spikes/interaction/run_presence_reveal_e2e.py`（8/8，已纳入 `verify_all.sh`）。

## 不抢焦点浮动面板 `hn-surface`（2026-12-25）

- `<meta name="hn-surface" content="popup|layer">` 在 macOS 真窗模式下使用 `NSPanel`（`NSWindowStyleMaskNonactivatingPanel`、`becomesKeyOnlyIfNeeded`、`floatingPanel`），用 `orderFrontRegardless` 展示，不调用 `makeKeyAndOrderFront:` 与 `activateIgnoringOtherApps:`，因此**不会在出现时抢走当前前台应用的键盘焦点**，适合浮层、快捷面板、辅助工具窗。未声明 `hn-surface` 的窗口行为不变。
- 验证：`spikes/interaction/run_popup_surface_e2e.py`（12/12，已纳入 `verify_all.sh`）。

## 窗口位置记忆与输入正则校验（2026-12-25）

- **窗口位置记忆**：macOS 真窗在关闭时（以及位置移动后每 500ms 轮询）把当前位置写入 `~/.html-native/geometry/<页面路径哈希>.json`；下次打开时若页面未显式声明 `@x,y` 且未设 `HN_WINDOW_POS` 探针钉位，则自动恢复到上次位置。优先级：`HN_WINDOW_POS` > 页面显式 `@x,y`（有声明时优先尊重页面）> 记忆文件（页面无 `@x,y` 时）> 屏幕居中；窗口尺寸保持 manifest 声明值以匹配固定帧缓冲。
- **`pattern` 正则属性**：`<input>`/`<textarea>` 支持标准 HTML `pattern` 正则属性，提交时与 `required` 一并校验（不匹配则拦截并标红框、聚焦首个无效项）。host 提供新导入 `hn:os/util regex_match`（POSIX ERE 全串匹配，自动把常见 JS 简写 `\d`、`\w`、`\s` 展开为标准字符类，正则语法错误返回不匹配）。
- **A2UI `validationRegexp`**：`TextField` 的官方 `validationRegexp` 属性自动编译为 HTML `pattern`，复用上述校验链路。
- 验证：`spikes/interaction/run_geom_and_pattern_e2e.py`（7/7，已纳入 `verify_all.sh`），在隔离 HOME 中用真实 Cocoa 窗口跨进程验证位置落盘、恢复与优先级。

## `<select>` 下拉弹层与必填校验视觉反馈（2026-12-25）

- **下拉弹层**：点击 `<select>` 在原位置下方（空间不足时翻转到上方）绘制原生下拉浮层列表（高亮当前选中项、显示勾选标记）；鼠标悬停移动高亮、点击某一行完成选中并关闭弹层（自动触发 `change` hx 与表单值快照更新）；键盘 `Up/Down` 移动高亮、`Enter` 确认选择、`Esc` 取消关闭（`key_name` 支持 `"escape"`）；点击弹层与控件外部自动收起；弹层打开期间点击不会穿透到底层元素。
- **`required` 失败红框**：`required` 提交校验失败时给所有无效必填输入框绘制红色边框（`#ff4d4f`），输入非空内容后自动清除。
- **截图时序修复（`pending_shot`）**：修复 daemon 模式下 `event` 返回后立即 `shot` 截到重绘前旧帧的问题——当 `shot` 到达时若刚有事件被消费（脏帧尚未 `present`），host 暂挂该截图请求，等下一次 `frame.present` 写屏后写出最新帧再回包（200ms 无重绘超时兜底写当前帧，不死等）。
- 验证：`spikes/interaction/run_select_popup_e2e.py`（7/7，已纳入 `verify_all.sh`），含像素级高亮条显隐与红框显隐断言。

## `hx` 表单参数作用域隔离（按 `<form>` 子树收集，2026-12-26）

- 提交 `<form>` 本身或点击表单内提交按钮触发 `hx-get`/`hx-post` 时，编码的表单字段**只收集该 `<form>` 子树**内的成功控件（有 `name`、非 `disabled`、checkbox/radio 需勾选、`button/submit/reset` 类按钮不编码进 body），同一页面上的其它表单字段不会再串进请求。
- 同步请求路径（`hx_perform_node`）与交互模式下的异步 HTTP job 路径（`hx_every_parts`）共用同一套 `form_scope_root` 作用域判定；非表单容器（如 `<div hx-post>` 无 `<form>` 祖先）保持整页编码的旧行为兼容。
- 验证：`spikes/hx/run_form_scope_e2e.py`（8/8，含 submitter 参数验证，已纳入 `verify_all.sh`），通过本地临时 HTTP 服务捕获真实请求 query 断言双表单字段互不串扰、未勾选与 disabled 字段排除（探针显式以宿主 `--allow-host 127.0.0.1` 授权回环出站网络）。

## `hx-trigger` 默认值按 htmx 规范对齐（2026-12-26）

- 未显式声明 `hx-trigger` 时按元素类型取原生默认触发器（对齐 htmx）：
  - **`<form>`**：默认 `submit`（点击表单内部任意区域或勾选 checkbox 不再误触发整个表单的 hx 请求；点击表单内 `type="submit"` 或缺省 `type` 的 `<button>`、或 `<input type="submit">` 时提交整个表单参数）；
  - **`<input>` / `<select>` / `<textarea>`**：默认 `change`（如 `<select hx-get="...">` 不写 `hx-trigger` 即可在选项变化时直接发起请求，鼠标点选与键盘上下切换 option 均触发）；
  - **按钮及其它元素**：默认 `click` 保持不变；显式 `hx-trigger` 声明优先于默认值。
- 验证：`spikes/hx/run_default_triggers_e2e.py`（4/4，已纳入 `verify_all.sh`）与既有 `hx_e2e`（69/69）全部通过。

## 校验错误提示气泡（2026-12-27）

表单 `required` / `pattern` 提交校验失败时，除输入框红框外，还在无效输入框下方（空间不足时翻到上方）绘制深色圆角错误气泡（红边 + 浅红提示文字）：
- 文案优先级：控件 `data-error` 属性自定义文案 > `pattern` 不匹配默认「输入格式不正确」> `required` 空值默认「此字段为必填项」；
- 同一表单内所有无效项都会各自显示气泡，填入合法值/通过 `input` 事件修正后对应气泡自动清除；页面热更时清空全部错误状态；
- 验证：`spikes/interaction/run_validation_bubble_e2e.py`（4/4，已纳入 `verify_all.sh`）。

## 原生表单 `type="reset"` 重置（2026-12-25）

- 支持 `<button type="reset">` 和 `<input type="reset">`：点击后把所属 `<form>` 内所有表单控件恢复为 **HTML 声明的初始默认值**（`input` 的初始 `value` 与 `checked`、`textarea` 初始文本、`option` 初始 `selected`），并清除这些控件的 `required`/`pattern` 校验失败红框。
- **初始快照机制**：初次解析和热更新后，引擎把各控件声明的初始值记录在节点自身的内部 `data-hn-i*` 属性中（不覆盖已记录值），因此快照随 DOM 节点走，不受节点 id 重排或局部 DOM 更新影响；输入过程中不会覆盖初始记录。
- **不触发提交**：reset 按钮点击明确不执行 `hx` 提交或表单提交校验；同表单内的普通提交按钮行为不受影响。无 `<form>` 祖先或普通 `type="button"` 按钮不会触发重置。
- 验证：`spikes/interaction/run_form_reset_e2e.py`（6/6，已纳入 `verify_all.sh`）——验证修改文本与勾选状态后两种 reset 按钮都能精确恢复初值且不触发 hx，并设置正常 hx 提交按钮作对照证明其仍正常触发。

## 表单约束与 `hx-trigger="input/change"`（2026-12-25）

- **`maxlength`**：输入框/文本域按 Unicode 码点数限制最大长度（含通过 `input` 注入事件的路径），中文与 emoji 均按完整码点计。
- **`required` 原生校验与 Enter 提交**：在 input 中按 Enter 提交时检查祖先 `<form>` 内的 `required` 控件（文本空值、未勾选 checkbox/radio），第一个无效项获得焦点并阻止提交（日志 `form: validation failed required id=...`）；全部有效时若当前控件自身无 `hx-get`/`hx-post`，自动查找所在 `<form>` 内第一个带 `hx` 的提交控件执行（原生表单提交语义）。
- **`hx-trigger="input"` 与 `hx-trigger="change"`**：用户键入改变值时触发 `input` 绑定的 hx 请求（装载时不触发）；checkbox/radio 切换时触发 `change` 绑定的 hx 请求。支持 `sys://` 与 HTTP 后端。
- 验证：`spikes/interaction/run_form_constraints_e2e.py`（8/8，已纳入 `verify_all.sh`）。

## 玻璃化透明背景（`hn-glass`）与默认圆润半圆角（2026-12-26）

- **`hn-glass` 毛玻璃窗口**：在 `<head>` 声明 `<meta name="hn-glass" content="1">` 即可开启 macOS 系统级毛玻璃透明窗（自动带无边框与 alpha 透明通道）：
  - 宿主在窗口底层放置原生 **`NSVisualEffectView`**（`BlendingModeBehindWindow` 模糊桌面/背后窗口、`StateActive` 常亮、深色 `DarkAqua` 外观保证浅色文字清晰），引擎的绘制视图叠在毛玻璃上方且**不再绘制实色 body/html 背景**（清屏为全透明 `alpha=0`），半透明圆角卡片以 alpha 叠合在真实模糊桌面上，视觉上与桌面融为一体；
  - 支持 `<meta name="hn-glass-material" content="popover|sidebar|hud|under-window">` 切换毛玻璃材质（默认 `popover`）；圆角外轮廓通过 layer `cornerRadius`（默认 **18px**，可用环境变量 `HN_GLASS_RADIUS` 覆盖）与 `masksToBounds` 把四角裁成圆润弧线，彻底消除直角边框感。
  - **无感出现（默认）**：玻璃窗默认以 **NSPanel 非激活形态**出现（`NSWindowStyleMaskNonactivatingPanel` + `becomesKeyOnlyIfNeeded` + `floatingPanel`，只 `orderFrontRegardless` 不上屏激活），**不激活本 App、不抢键盘焦点、不改变前台 App**（打开前/中/后前台应用保持不变，`key=0 active=0`），也不移动鼠标指针；配合默认淡入与不占 Dock（`hn-presence=ghost`）就是“浮在桌面上的一层玻璃”。如确实需要可输入的激活窗口，可显式声明 `<meta name="hn-activate" content="1">`（回到普通 NSWindow 激活路径）；反过来普通非玻璃窗也可用 `hn-activate="0"` 强制无感出现。**出现位置若盖在鼠标指针上，会在显示前先挪到指针下方/上方（屏幕可见区内）**，避免窗口出现瞬间截获用户正要点的鼠标事件（实测把光标移到窗口预定位置时日志输出 `repositioned to avoid covering mouse cursor` 且窗口移到指针之外）。纯展示类玻璃窗可再加 `hn-click-through` 让鼠标点击穿过（不影响下方窗口操作）。
- **默认组件半圆角柔和化**：UA 样式把 `button` / `select` 默认圆角从 5px 提至 **9px**，`input` / `textarea` 默认圆角从 4px 提至 **8px**，降低默认直角生硬感（卡片主题默认 12px 圆角保持）。
- - **玻璃组件默认质感**：开启 `hn-glass` 时自动注入可被作者 CSS 覆盖的默认组件样式（文字亮白清晰；`button`/`input`/`select`/`textarea` 默认 `rgba(255,255,255,0.13)` 半透明玻璃底 + 24% 白描边 + 10px 圆角，卡片/对话框默认 16px 圆角玻璃底），不需要逐个手写 CSS 也有统一协调的毛玻璃观感。按钮内置即时 **`:hover` 微亮（白色透明度 17%→26%、描边增强）与 `:active` 按压淡蓝反馈**（刻意不加 `transition` 以免使全页动画标记 `has_anim` 变 true 而退化成非零克隆样式缓存）。
验证：`demos/glass.html` 演示页与 `spikes/interaction/run_glass_e2e.py`（15/15，含 NSPanel 非激活 / key=0 active=0 / 前台 App 不变 / 光标避让 / hn-activate=1 退出开关等无感断言，已纳入 `verify_all.sh`）；多动作表单示例见 `demos/glass-actions.html`——验证宿主毛玻璃创建日志、引擎缓冲四角 alpha=0 与半透明卡片叠层、玻璃视图内按钮 hx 点击正常，并用真实桌面 `screencapture` 验证窗口四角像素透出外部桌面（圆角裁剪生效）以及默认 UA 按钮圆角无直角尖角。无感化配合 `hn-presence="ghost"`（不进 Dock）与 `hn-reveal` 平台淡入（玻璃窗默认同样走平台淡入）。

## `hx` submitter 参数与 `<progress>` 不确定进度动画（2026-12-26）

- **submitter 按钮参数**：表单作用域提交时，若触发提交的是带 `name` 属性的 submit 按钮（`<button type="submit" name="action" value="save">` 或 `<input type="submit" ...>`），除表单字段外自动附带该按钮的 `name=value` 参数（未写 `name` 不附带，disabled 按钮不附带）；非表单作用域（非 form 触发器）不附带。
- **`<progress>` 不确定进度模式（indeterminate）**：当 `<progress>` 不带 `value` 属性时，绘制一个占槽宽 35% 的蓝色圆角滑块，以 1.6s 周期在轨道内三角波平滑往返滑动表示进行中（下载中 / AI 生成中状态）；引擎自动检测到页面含无 `value` 的 `<progress>` 时进入连续动画帧循环驱动重绘；显式带 `value` 的进度条保持静止。验证：`run_indeterminate_progress_e2e.py`（2/2）验证滑块位置随时间移动且宽度恒为槽宽 35%、同时 determinate 进度条两帧像素零差异。

## `<meter>` 计量条与 CSS 属性选择器完整单测（2026-12-25）

- **`<meter>` 计量条**：作为原生 replaced 元素（默认尺寸 80×16px，可用 CSS 覆盖宽高）绘制区间计量条；解析 `min`/`max`（默认 0/1）、`low`/`high`（默认 33%/67%）、`optimum`（默认 50%）与 `value`，按 HTML 规范判定当前值所处区间是否最优，自动选择绿色（最优区间）、黄色（次优区间）或红色（最差区间）填充，并受 `[0,1]` 比例截断保护。验证：`run_progress_tooltip_e2e.py` 增加 3 项像素颜色断言（总计 7/7）。
- **CSS 属性选择器全面单测与规范加固**：`match_attr` 审计确认 `^=` / `$=` 对空字符串模式未按 CSS 规范拒绝匹配（已补 `!want.is_empty()`，`~=` 同步补齐）；新增 `css_wbtest.mbt` 全操作符测试（Exists/Equals/Includes/DashMatch/Prefix/Suffix/Substring、大小写不敏感 `i` 标志、空模式不匹配与缺失属性不匹配），native 单测总数 **135/135** 通过。

## 原生 Popover API（`popover` + `popovertarget`）与属性选择器修复（2026-12-25）

### Popover 弹出层
- **无 JS 开关**：`<button popovertarget="<id>">` 默认切换目标 `<div popover>` 的打开状态（支持 `popovertargetaction="show|hide|toggle"`）；打开状态通过 DOM `open` 属性驱动（`open` 自动参与样式/布局缓存失效）。
- **`popover="auto"`（或空值默认）自动互斥**：打开一个 auto popover 会自动关闭其它已打开的 auto popover（`popover="manual"` 独立共存不受互斥影响）。
- **Light dismiss（外部点击自动关闭）**：点击非 auto popover 内部的任意区域自动关闭打开的 auto popover（`popover="manual"` 不会被外部点击关闭，符合原生规范）。
- **`Esc` 关闭**：按 Escape 关闭所有打开的 auto popover。
- 外观样式完全交由作者 CSS 控制（不新增全局 `[popover]` UA 规则以避免干扰通用布局）。已知边界：首版按声明位置面板呈现，锚点跟随定位与 `::backdrop` 暂未实现。
- 验证：`spikes/interaction/run_popover_e2e.py`（6/6，已纳入 `verify_all.sh`）。

### 修复 CSS 属性存在选择器 `[attr]` 反向匹配 bug
- 修复 `engine/css/selector.mbt` 的 `match_attr`：此前 `doc.get_attr(node, name)` 返回 `None`（元素**不存在**该属性）时写了 `a.op is Exists` 返回 `true`，导致 `[required]`、`[disabled]`、`[open]`、`[popover]` 等属性存在选择器错误地匹配了所有**没有**该属性的元素！现已修正为 `None => false`（属性不存在时不匹配任何属性选择器）。
- 新增 native 单测验证 `input[required]` 与 `div[open]` 只作用于带属性的元素（native 总数 **134/134** 通过）。

## 原生 `<dialog>` 对话框（无 JS 声明式控制，2026-12-25）

- **默认显隐**：`<dialog>` 未声明 `open` 属性时不参与布局也不绘制（符合原生语义）；带 `open` 属性时按对话框块显示，提供默认 UA 面板样式（圆角、边框、背景色、内边距），作者 CSS 可正常覆盖。
- **按钮 `commandfor` / `command` 控制**（HTML Invoker Commands 标准）：在按钮上写 `commandfor="<dialog-id>"` 配合 `command="show-modal"`（或 `"open"`）打开、`command="close"` 关闭，不写 `command` 默认 `"toggle"` 切换开关。
- **`form method="dialog"` 关闭**：`<dialog open>` 内的 `<form method="dialog">`（或按钮 `formmethod="dialog"`）里的按钮被点击时自动移除所属 `<dialog>` 的 `open` 属性将其关闭。
- 全程无页面 JS，DOM `open` 属性变化触发正常样式重算、布局重排与快照更新。已知边界：当前按文档流对话框面板呈现，尚未实现顶层独立 modal 窗口叠加或 `::backdrop` 全屏遮罩层。
- 验证：`spikes/interaction/run_dialog_e2e.py`（5/5，已纳入 `verify_all.sh`），通过像素检测对话框面板背景框的出现与消失覆盖初始隐藏、`show-modal` 打开、`form method="dialog"` 关闭与 `commandfor` 重复 toggle。

## 原生 `<progress>` 进度条与悬停 `title` 提示浮层（2026-12-25）

- **`<progress>` 进度条**：`<progress>` 作为原生 replaced 元素参与布局（默认尺寸 160×16px，作者可用 CSS 或 `width`/`height` 覆盖）；绘制时读取 `max`（默认 1）与 `value`（默认 0）计算比例填充圆角进度条，越界值自动截断到 `[0, max]`，不再显示 fallback 占位文本。
- **悬停 `title` 提示（tooltip）**：鼠标停留在带非空 `title` 属性（或子节点继承最近祖先 `title`）的元素上满 **600ms** 后，在元素下方（空间不足时翻到上方）绘制深色圆角提示框与提示文本（超长自动截断至 80 码点）；鼠标移开或切换悬停目标后自动消失。利用主循环每 250ms 的自然唤醒周期检查 tooltip 到点重绘，不增加常驻空转线程。
- 验证：`spikes/interaction/run_progress_tooltip_e2e.py`（4/4，已纳入 `verify_all.sh`）——像素测量 200px 进度条在 25% / 75% 下分别填充约 50px / 150px，验证 tooltip 在悬停未满 600ms 时不出现、满后出现、移走后消失。

## `text-overflow: ellipsis` 文本截断省略号（2026-12-25）

`ComputedStyle.text_overflow` 原本已解析但未在绘制时生效。现在普通文本 run 绘制时检查父元素 `text-overflow`：当父元素声明 `text-overflow: ellipsis` 且该文本 run 宽度超出父块内容可用宽度（扣除 padding）时，通过**二分查找**找到能连同 `"…"` 一起放进剩余宽度的最长码点前缀，绘制为 `前缀 + "…"`；不溢出的文本走原路径（零像素变化、零额外测量开销）。
验证：`spikes/interaction/run_ellipsis_e2e.py`（3/3，已纳入 `verify_all.sh`）——验证省略号墨迹出现在容器右内边界内侧、`ellipsis` 与 `clip` 输出不同、未溢出短文本在两种模式下逐像素完全一致。已知范围：针对父块内单行/不自动换行（如 `white-space: nowrap`）场景，多行自动换行文本的逐行末行截断暂未覆盖。

## 剪贴板三件套（`Cmd+X/C/V`）与拖拽 / Shift 选区（2026-12-25）

- **输入框鼠标拖拽选区**：在输入框内按住拖动选择任意片段，输入文字或粘贴可直接替换选区；
- **`Shift+方向键` / `Shift+Home/End` 选区**：按住 Shift 按左右方向键或 Home/End 键盘扩展选区（锚点固定，取消 Shift 按方向键收起选区）；
- **`Cmd+X` 剪切 / `Cmd+V` 粘贴**：输入框内 `Cmd+X` 将选中片段写入剪贴板并删除原位置文本；`Cmd+V` 从系统剪贴板读取文本粘贴到光标处或替换选区（遵循 `hn-system` 的 `clipboard` 权限与 `maxlength` 上限）。
- **修复 `popen`/`pclose` 读取剪贴板恒为空的存量 bug**：此前为自动回收 `sys://open`/`sys://notify` 启动器子进程将 `SIGCHLD` 设为 `SIG_IGN`，内核会自动回收子进程导致 `pclose()` 内部 `waitpid` 返回 `ECHILD`（`pclose` 返回 `-1`）；而 `sys_clip_get` 等代码因 `pclose != 0` 把已经通过管道读到的正确文本清空（或误判命令失败）。新增 `pclose_pipe` 封装将 `ECHILD` 视为正常完成，一次性修好 `sys://clipboard/get` 与本地命令管道读取。
- 验证：`spikes/interaction/run_clipboard_keys_e2e.py`（4/4，已纳入 `verify_all.sh`）。

## 输入框内选区与编辑替换（2026-12-25）

- **双击选词**：双击 `<input>` / `<textarea>` 中的单词自动选中整词并在框内绘制蓝色选区高亮；
- **选中即替换/删除**：选中后输入字符（含中文 IME 上屏路径共用的 `text` 插入）直接替换选中内容；按 Backspace/Delete 删除选中区间；按方向键/Home/End 移动光标自动取消选区；
- **输入框专属 `Cmd+A` 与 `Cmd+C`**：焦点在输入框时 `Cmd+A` 全选**框内文本**（不触发页面文档全选），`Cmd+C` 复制框内选区内容到系统剪贴板；
- **修复快捷键字符串入输入框的 bug**：此前快捷键分支（`Cmd+A`/`Cmd+C`）处理完后会继续落入普通文本键入分支，把 `'a'`/`'c'` 当作正文插入输入框；现已排除带 `Cmd`/`Ctrl`（`mods & 10 != 0`）修饰键的字符键入（保留 `Option` 组合输入特殊符号）。
- 验证：`spikes/interaction/run_input_selection_e2e.py`（5/5，已纳入 `verify_all.sh`）。

## 文本拖拽选择与 `Cmd+C` 复制（2026-12-25）

新增 `engine/cmd/engine/selection.mbt`（纯通用引擎实现，无平台专属代码）：
- **拖拽选区**：在普通非表单文本上按下并拖动鼠标（超过 3px 阈值判定为拖拽，避免普通点击误残留选区）即可实时选择文本，点击输入框/按钮或点击空白处自动清除旧选区；
- **码点级映射**：将屏幕像素坐标映射到 `layout.text_runs` 中最近的码点偏移（用前缀文本实际测量宽度匹配，中英文混排与 emoji 均按完整码点处理），跨行选区自动用换行符连接，同行相邻 run 直接拼接原文；
- **高亮绘制**：在 `paint_document` 末尾叠画半透明蓝色高亮矩形（文字透过 alpha 保持可读）；
- **双击选词**：450ms / 8px 内的连续第二次点击识别为双击，自动选中整词（连续字母/数字/下划线或非 ASCII 连续词组，空白和标点为词边界），选中后高亮保持，可直接 `Cmd+C` 复制。
- **`Cmd+A` 全选与 `Cmd+C` 复制**：`Cmd+A` 全选文档可见文本（多段落以换行连接），按 `Cmd+C`（或 Ctrl+C）将选中内容经 `sys://clipboard/set` 写入系统剪贴板。遵循 `hn-system` 权限模型：页面需声明 `<meta name="hn-system" content="clipboard">` 才允许写剪贴板（未声明时 host 安全拒绝）。
- **宿主配套**：daemon `event` 的 `key`/`keydown` 支持可选 `text` 字段及单字符 `key_name` 映射（如 `key_name:"c"` 自动置 `key=PRINTABLE` 与 `text="c"`），便于 agent 注入组合快捷键。
- 验证：`spikes/interaction/run_text_selection_e2e.py`（6/6，已纳入 `verify_all.sh`，含双击后 `pbpaste` 精确读出单个单词 `'desktop'`）——像素断言蓝色高亮出现与消失、用 `pbpaste` 实测系统剪贴板拿到精确选中子串 `"Hello desktop co"`（测试后恢复原剪贴板内容）、验证未声明权限页面无法改写剪贴板。

## `<table>` 表格布局（2026-12-25）

新增 `engine/layout/table.mbt`：当 `<table>`（或 `display: table`）包含真实 `<tr>` 子行（支持 `<thead>`/`<tbody>`/`<tfoot>` 分组、`display: table-row` / `table-cell`）时按表格列/行排版：
- 按各列固有内容宽度求和，结合容器可用宽度自动分配列宽（宽于内容时均摊多余宽度铺满容器，窄于内容时按比例压缩，单列最小 24px）；
- 支持 `colspan` 跨列合并（合并单元格宽度等于各跨列之和，内容需求宽按缺口分摊）；
- 每行高度取该行各单元格在对应列宽下的自然高度最大值，所有单元格铺满整行高（对齐成真正的网格），同时放置行/分组背景框使 `tr`/`thead` 背景色正常绘制；纯文本单元格（无子元素）内容在行内自动垂直居中（符合浏览器 `td/th` 默认观感）。
- 兼容保护：若 `<table>` 内没有表格行（如历史页面用 `<table>` 包裹普通 `<div class="row">`），自动回退普通块流布局，不改变原渲染行为。
- **已支持 `rowspan` 跨行合并（2026-12-25 补）**：基于网格占用矩阵进行 CSS 表格自动放置（后续行自动跳过被上方 rowspan 占据的列），跨行单元格一次性铺满所跨各行的总高度；若跨行内容高度超过各跨行初始高度之和，缺口均摊分配到所跨各行。仅 `border-collapse` 边框合并暂未实现（各单元格独立边框）。
- 验证：native 新增 3 个布局单测（总计 132/132 通过）及像素级真渲染验证（`demos/table.html` 表头色带横贯多列对齐）。

## 原生 `disabled` 禁用态（2026-12-25）

引擎完整支持 HTML `disabled` 属性的交互语义（复用已有的 CSS `:disabled` 伪类与 UA 半透明样式）：
- 禁用按钮点击不触发 `hx-get`/`hx-post`，Space/Enter 键亦不触发；
- 禁用的 checkbox/radio 点击、按 Space、或点击其关联 `<label for>` 都不会切换 `checked` 状态；
- 位于 `<fieldset disabled>` 内的控件一并按禁用处理（`fieldset` 祖先检查）；
- 禁用控件不进入 `Tab`/`Shift+Tab` 焦点环（`is_focusable` 拦截）；禁用的 `<select>` 点击不会展开下拉弹层；
- 未禁用控件的交互完全不受影响。
验证：`spikes/interaction/run_disabled_e2e.py`（8/8，已纳入 `verify_all.sh`）。

## 真窗上屏性能实测与观测指标（2026-12-25）

用 `--bench` 新增的 `avg_win_present_ms` 指标对 macOS 真窗上屏通路做实测定位：在 600×400 带半透明圆角与边框页面连续 40 次鼠标交互中，宿主 `hn_window_present` 平均仅 **~0.44–0.53ms/帧**（`avg_present_ms` 含像素拷贝仅 ~0.05ms），guest 侧稳态 `paint` 约 **6.83ms/帧**——真窗整条渲染+上屏链路约 **7.3ms/帧**，远低于 16.67ms 的 60fps 帧预算。上屏通路不是瓶颈，因此保持现有像素预乘与 CoreGraphics 绘制实现不变（遵循“简单优先、不优化非瓶颈代码”原则），仅保留 `--bench` 汇总中的 `avg_win_present_ms` 观测指标供持续监测。

## 交互全帧 P95 压入 60fps 区间（2026-12-25）

针对 Phase 2 出口判据“完整帧 P95 ≤16.67ms”的三处实测驱动优化（均无近似、缓存 A/B 像素零差异验证）：
1. **无动画时样式零克隆共享**：CSS 文本（含内联 `style`）不含动画或 transition 时，干净样式复用与部分伪类复用直接共享 `base_styles` 引用而不调用 `clone_values()`（消除每帧克隆 8000 个 ComputedStyle 的分配与 GC 停顿），并跳过空动画/过渡遍历。
2. **部分伪类重算只比对受影响节点的布局属性**：`:hover` 等局部伪类重算前后，仅对受影响祖先/自身链节点（几十个）的 `to_layout_style` `StyleView` 做字段级精确相等比较（`layout_view_eq`）。若未变（如只改了颜色/背景），直接复用布局缓存并跳过对 8000 个节点的 `compute_layout_style_sig` 字符串哈希遍历。
3. **宿主 `frame.present` 惰性 FNV 哈希**：每帧 4.6MB 像素的串行 FNV-1a 哈希实测吃掉约 4.9ms/帧（依赖链乘法延迟），改为第 1 帧与 `--verbose` 即时计算（保留原精确日志兼容 phase0 探针）、后续交互帧只 `memcpy` 像素并打轻量进度日志，`--bench` summary 输出前若标记过期再补算最后一帧的真实 FNV-1a。

**实测结果**（`demos/bench/run_fullframe_bench.sh`，2000 卡片 1280×900 真实鼠标移动交互走完整 style+layout+paint+present）：P50 从约 23ms 降至 **13–14ms**，P95 从约 22–29ms 降至 **14–16ms**，所有交互帧 `layout_reuses` 100% 命中。`verify_all.sh` 全帧默认预算门禁从 40ms 收紧至 **25ms**（可用 `FULLFRAME_P95_LIMIT_MS` 环境变量按机器调整），本轮全量实测 **15ms**。

## 沙箱资源与执行限额（2026-12-25）

- **线性内存上限**：默认 **512MB** 启用（`--max-memory-mb` / `HN_MAX_MEMORY_MB` 可调整，0 为关闭），对正常运行无性能损耗。
- **执行超时中断**：`--exec-budget-ms N`（或 `HN_EXEC_BUDGET_MS=N`）启用基于 Wasmtime epoch 的超时中断：guest 连续在纯 wasm 中运行超过 N ms 不调用 host 即被 `interrupt` trap 终止；调用 host 事件/时间接口会自动续期，正常交互和定时轮询不受影响（默认关闭以保证光栅 60fps 零插桩开销）。

## 表单与选择器补充（2026-12-25）

- `<label for="id">` 点击原生激活关联的 input（checkbox/radio 切换焦点等），支持无 JS 用 CSS `:checked` + `~` 实现 Tab 切换与弹层开关。
- `input[type="range"]` 绘制轨道与滑块（读取 `min`/`max`/`value` 比例）；daemon `event` 支持 `kind="input"` 或 `kind="change"`（参数 `target` 为元素 id，`value` 为新值），可在引擎 DOM 中直接设置 input/textarea/select 的值并刷新快照。
- daemon `eval` 支持 `document.getElementById("id").checked`（返回 `"true"`/`"false"` 字符串），`.value` 读取对含空字符串的值同样准确。

## flex-shrink 弹性收缩与 min/max 尺寸约束（2026-12-25）

布局引擎已支持 CSS `flex-shrink`（row 与 column 主轴）与 `min-width`/`min-height`/`max-width`/`max-height`：
- **收缩（shrink）**：flex 子项总主轴尺寸超过容器可用空间（扣除 `gap`）时，按 `flex_shrink × 当前尺寸` 权重分配收缩量；`flex-shrink: 0` 的项保持原尺寸；触达 `min-width`/`min-height`（默认 0）下限的项被冻结，剩余缺口继续在未冻结项之间按权重分配，直到主轴总长收回到可用空间内。
- **增长上限（max-*）**：`flex-grow` 分配同样支持 `max-width`/`max-height` 上限，达到上限的子项提前冻结，多出来的剩余空间自动分给尚未达到上限的其他 `flex-grow` 项（总空间仍被精确分完）。
- **普通块/固定盒钳制**：`box_w_of`/`box_h_of` 与布局入口同时应用 min/max 钳制（支持 px 与百分比经 `LengthContext` 换算，含 border-box/content-box 口径换算）。

## 3D HTML 活纹理（`<hn-mesh hn-tex="#id">`，2026-12-24）

将任意 DOM 子树作为 3D 平面的活纹理渲染并支持交互命中（无页面 JS）：

```html
<hn-mesh geo="plane" hn-tex="#panel" plane-w="2.6" rotate="0 20 0" camera="0 0 3.6" fov="45" style="width:840px;height:440px"></hn-mesh>
<div id="panel" style="width:360px">…含 input 与 hx 按钮…</div>
```

- **活纹理渲染**：引用目标 `id`（`#id` 或裸 `id`）的 DOM 子树被独立排版渲染成快照并贴到 3D 平面上；支持 `rotate="rx ry rz"`、`position="x y z"`、`camera="ex ey ez"`、`fov`、`plane-w`/`plane-h`（默认宽 2.4、高按贴图宽高比）、`tex-width`/`tex-height`（快照像素尺寸）、`hn-spin`/`hn-spin-x`。
- **源子树去重**：被任一 `hn-tex` 引用的源 DOM 节点自动从普通 2D 页面流中跳过布局与绘制（无需再写 `left:-5000px` 隐藏），但在快照中正常绘制。
- **缓存与命中**：按 `(快照尺寸, 子树签名)` 缓存纹理；鼠标事件通过相机射线与 3D 平面精确求交得到交点，再映射为快照局部坐标走 `hit_test_subtree`——点击 3D 面板里的按钮触发 `hx`（支持换入页面其他位置的 DOM）、点击输入框聚焦并键入文本均可用。
- 演示与探针：`demos/html3d-tex.html`、`bash spikes/html3d/run_e2e.sh`（6 断言，已纳入 `verify_all.sh`）。

### `<hn-scene>` 多网格混排与遮挡（同日补充）

当 `<hn-scene>` 包含 ≥2 个 `<hn-mesh>` 或任一 `<hn-mesh>` 带 `hn-tex` 时，进入多网格场景渲染器（`engine/cmd/engine/scene3d_multi.mbt`）：
- 普通几何体（`geo="box|sphere|cylinder|plane"`、`src="*.obj"`）与多个 `<hn-mesh geo="plane" hn-tex="#id">` HTML 面板共享同一相机与深度缓冲，每个 mesh 支持独立的 `position="x y z"`、`rotate="rx ry rz"`、`plane-w`/`plane-h`、`color` 与 `hn-spin`；`<hn-scene>` 上支持 `camera`/`target`/`fov`/`hn-spin` 与 `<hn-light>`。
- **全场景射线求交与遮挡**：点击通过 Möller–Trumbore 算法遍历场景所有网格三角形求最近交点 `t`；只有最近命中的网格是 HTML 面板时才用其 UV 映射到对应 DOM 元素（普通几何体挡在面板前会**拦截点击、绝不穿透**）。
- 验证：`demos/scene3d/multi.html`（双 HTML 面板各自独立交互）、`demos/scene3d/multi-occlude.html`（球体遮挡面板按钮）、探针 `bash spikes/html3d/run_multi_e2e.sh`（6 断言，已纳入 `verify_all.sh`）。

## IME 中文输入法组合输入（2026-12-25）

- **macOS 真窗**：`hn_window_macos.c` 的 view 实现 `NSTextInputClient`（`interpretKeyEvents` / `insertText` / `setMarkedText` / `unmarkText` / `hasMarkedText` / `markedRange` 等），按键优先交给系统输入法处理，组合文字与最终上屏文本通过新事件 `EV_IME(12)` 回传引擎。
- **组合预览与上屏分离**：组合期间输入框 `value` 保持不变，未上屏拼音/候选串只在画面里叠加显示并加下划线；确认（`insertText`）后才写进 `value` 并触发后续绘制/hx 表单值。`Esc` 在存在组合串时交给输入法取消组合，不在组合中时关闭窗口。
- **候选窗锚点跟随光标**：新增导入 `hn:os/window caret_rect(x, y, w, h)`（窗口内容 CSS 像素坐标）。引擎每次 present 后计算聚焦输入框的光标矩形——普通 2D 流（含滚动偏移）、`canvas content="drawable"` 缩放放置（逆/正放置矩阵）或 3D HTML 面板（`model * view_proj` 正投影）——传给宿主；AppKit `firstRectForCharacterRange:` 用 `convertRectToScreen:` 把它返回给系统输入法，使候选条紧贴光标。验证：`spikes/interaction/run_caret_e2e.py`（10/10，覆盖 2D/Canvas/3D 并核对宿主 `stats` 收到的坐标）。
- **可测接口（无需真人敲键盘）**：daemon `event` 支持 `kind="ime"`（`value` 文本；默认仅更新组合预览，传 `"commit":true` 或 `"mode":1` 上屏提交）；`--events` 脚本支持 `ime <text>`（预览）、`commit <text>`（上屏）与 `ime-end`（结束组合）。验证：`spikes/interaction/run_ime_e2e.py`（7/7）。

## 输入默认动作、滚轮滚动与 host 强制权限（2026-12-24）

- **表单原生默认动作**：点击或 Space 切换 `input[type=checkbox]` 的 `checked`（支持 `:checked` 选择器与表单编码）；radio 同名组互斥；点击 `<summary>` 切换父 `<details>` 的 `open`（未展开时非 `summary` 子树不布局、不绘制、不参与焦点遍历）。
- **文本光标与码点编辑**：`input`/`textarea` 支持 `Left`/`Right`/`Home`/`End` 移动光标、`Backspace`/`Delete` 按 Unicode 码点删光标前/后字符（含 emoji 代理对安全），真实鼠标点击按文本宽度定位光标并在绘制时显示光标竖线（按 `target` id 注入点击时光标默认置于文本末尾，符合准备输入语义）；daemon JSON 解析支持 `\uXXXX` 及 UTF-16 代理对转义（中文/emoji 文本注入无乱码）。验证：`spikes/interaction/run_cursor_e2e.py`（7/7）。
- **键盘**：`Tab` / `Shift+Tab` 在可聚焦元素（含 `summary`、带 `tabindex` 者）间正/反向循环；`Enter` 在聚焦的 `input`/`select`/`button` 上触发其自身或祖先 `hx` 载体请求。daemon `event` 支持 `kind="key"`（参数 `key_name`: `tab`/`enter`/`space`/`backspace`/`up`/`down`，或数值 `key` 与 `mods`）。
- **滚轮滚动**：`overflow: scroll | auto` 的容器响应 `EV_SCROLL`（在 `(x,y)` 处命中的最近滚动容器），通过布局坐标偏移实现（文本 run、内联片段、子盒同步平移，容器自身不动；嵌套滚动容器偏移按祖先链正确叠加），并支持 `overflow: scroll/auto/hidden` 命中裁剪与滚动条绘制；`canvas content="drawable"` 快照内子树的滚动同样支持。
- **页面权限默认拒绝（2026-12-25）**：完整引擎下，未声明 `<meta name="hn-system" content="...">` 的页面默认拒绝所有 `sys://` 访问（需显式声明如 `host,uptime`、`store`、`action`）；host 基策略 `--sys-policy` 作为外层边界取交集。`sys://open`（仅 http/https/mailto/file）与 `sys://notify` 在 macOS 上为真实系统调用。
- **host 强制权限**：host 直接从页面 `<meta>` 解析 `hn-system`/`hn-kv`/`hn-clipboard`/`hn-notify` 并在 `system.request` 入口强制执行（guest 调用 `set_policy("*")` 也无法绕过 manifest 限制）；热更换页时自动重载新页面的权限声明。
- 验证：`bash spikes/interaction/run_e2e.sh`（8/8）与 `bash spikes/security/run_host_policy_test.sh`（已纳入 `verify_all.sh`）。

## 同进程热更新与真窗可观测（2026-12-24）

- daemon `update`（以及源文件 mtime 变化触发的 watcher）在**同一进程与同一窗口内**重解析 HTML/CSS，pid 与窗口句柄保持不变；按 `id`（优先）或 `name` 保留 input/textarea/select 的当前值，重执行 `hx-trigger="load"`，清理旧动画状态并失效画布 `drawable` 快照缓存（字体缓存保留）。
- 完成重绘并 `present` 后，guest 调用新增导入 `hn:os/app reload_ack(ok)`；host 收到 ack 才向客户端返回 `{"ok":true,"reloaded":true,"in_place":true}`，保证后续 `text`/`shot` 读到新页面。
- window 子进程以 `--window --ipc` 启动：同一条 stdin/stdout JSON-lines 协议与 AppKit 事件泵并行工作，因此 window 模式同样支持 `text/shot/event/dom/eval/dump`。
- daemon `event` 新增 `kind="text"`（参数 `value` 为插入文本，送入当前聚焦 input/textarea），input 键入后实时更新 `values` 快照；`event` 的 `ok` 响应改为在 guest 排空该批事件后返回，保证紧随其后的 `eval/text/shot` 看到交互后的状态。
- 验证：`spikes/daemon/run_hotupdate.py`（18/18，已纳入 `verify_all.sh`）与更新后的 `run_window.py`（16/16）。

## 构建

```bash
cd engine && moon build --target wasm --release
# 产物：_build/wasm/release/build/cmd/engine/engine.wasm
```

## 约束

- 引擎代码只用 `--target wasm` 支持的能力；C 库不可链接（无 `extern "C"`）。
- 字符串是 UTF-16（MoonBit `String`）；HTML/CSS 源与输出纹理用 UTF-8 字节，边界转换集中在 loader/编码层。
- 不依赖外部 MoonBit 包作为运行时（可作为参考/fork；若 vendor 请保留 LICENSE 并放入本目录）。
- `moon test` 单元测试优先在 native 跑纯逻辑包（dom/html/css/style/render/scene）；`hn:os` FFI 只在 wasm 可执行包。

## 当前状态（Phase 0 完成，2026-12-17）

| 包 | 状态 | 说明 |
|---|---|---|
| `dom/html/css/style` | ✅ | 自研 HTML+CSS 超集解析/级联；33 测试；`engine/PARSER.md` |
| `layout` | ✅ | block/flex/absolute + 文本行（位图字体度量）；demo 布局已接通 |
| `render/scene` | ✅ | 软光栅 2D + 3D（z-buffer/纹理/光照）+ `render_tilt_card`/`render_image_mesh`/`render_cube`/Scene/OBJ；`engine/RENDER.md` |
| `cmd/engine` | ✅ | `_start`：读 page/asset → parse → cascade → layout → paint → `hn:os/frame.present`；bench 循环；位图 ASCII 文本；`hn:os` FFI |
| `host/` | ✅ | C host + MoonBit native host（Wasmtime C API + `hn:os` + PNG）；见 `host/README.md`、`docs/phase0-host-spike.md` |
| `demos/pseudo3d/` | ✅ | 伪 3D 展示/基准页、资产、截图；见 `docs/pseudo3d-baseline.md` |

### 构建/运行/测试

```bash
# 1) 纯逻辑测试（native；cmd/engine 标 wasm-only，根级也可跑）
cd engine && moon test --target native      # 54 passed: dom/html/css/style 33 + render/scene 21

# 2) 引擎 wasm（产出 engine.wasm + scene/bench/bench.wasm）
cd engine && moon build --target wasm --release

# 3) 宿主（C + MoonBit native；需要 Homebrew wasmtime/libpng；首次约 1.5s）
host/build.sh

# 4) 垂直切片：伪 3D 展示页 → PNG
./host/build/hn-host --page demos/pseudo3d/showcase.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/pseudo3d/screenshots/showcase.png --width 1280 --height 880
./host/build/hn-host --page demos/pseudo3d/bench.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/pseudo3d/screenshots/bench.png --width 1280 --height 880

# 5) raw 3D 基准 / 宿主 e2e
bash spikes/3d/run_bench.sh all
bash spikes/phase0/run_e2e.sh --no-build
```

### 页面声明（demo 已用）

| 声明 | 作用 |
|---|---|
| `<meta name="hn-window" content="1280x880">` / `hn-title` / `hn-theme` | manifest（host 预留；当前 headless 用 `--width/--height`） |
| `<meta name="hn-bench" content="120">` | 引擎渲染首帧后重复 119 帧并打 `bench:` 统计（host 收最后一帧） |
| `<meta name="hn-render-scale" content="67">` | 可选：3D 组件离屏小画布渲染后上采样（当前基准显示 100% 更快；保留待优化） |
| `<hn-mesh src cols rows effect amplitude phase rotate wireframe width height>` | 图片网格（wave/twist + 光照 + 纹理） |
| `<hn-scene width height background camera>` + 子 `<hn-mesh geo="box" src rotate>` + `<hn-light type="directional|ambient" intensity>` | 立方体场景（灯光参数当前用 studio 缺省；见 RENDER.md / 已知缺口） |
| CSS `perspective` + `.tilt-card` 的 `transform` + 子 `<img>` | CSS 3D 卡 → `render_tilt_card` |
| CSS 其余：flex/absolute/padding/margin/background/linear-gradient/border-radius/opacity/overflow/font-size/color | 2D 页面排版与绘制（见 `PARSER.md` 支持矩阵） |

### 已知缺口（Phase 0 诚实清单）
- 窗口/输入/IME、`hn:os/net`、TLS、纯 wasm 文本栈（当前位图 ASCII；CJK 走图片）未做。
- CSS 3D 只接"perspective 容器 + `.tilt-card` → tilt 卡渲染器"，不是通用逐元素 3D 合成；`<hn-scene>` 只接 cube；`<hn-light>` 参数未逐项映射；OBJ 未接入。
- `@keyframes` 未采样；calc()/Grid/伪元素/完整 html5lib 容错等见 `PARSER.md`。
- 性能：全页 1280×880 稳态 ~31 fps（32.2 ms/帧），未达 60 fps；优化路线见 `docs/pseudo3d-baseline.md` §4。
- Wasmtime 48.0.2 有 CVE，合入前升 48.0.11/51.0.1；`hn:os` 当前全量注册（无权限裁剪）；C99 旧引擎仍留作 oracle。


## M1 完成状态（2026-12-18）

- 入口 `cmd/engine` 现为事件循环：`app.interactive()` 为 0 时保持 one-shot / `hn-bench`（不启用组件缓存；M1 修复了 M0 背景缓存方向 bug，one-shot 现正确输出 `.page` 渐变，静态截图已更新）；为 1 时读 `app.interactive`/`window.open`/`event.next`，驱动 hover/active/focus、命中、光标、声明式 3D 动画与静态组件缓存。
- 新增：`engine/cmd/engine/{runtime,event}.mbt`、`engine/layout/hit.mbt`（+3 tests）、`hn:os` v0.2 FFI；`paint.mbt` 增加 `anim_ms`、`use_cache`、`hn-spin`/`hn-spin-x`/`hn-wave-speed`、`render_component_cached`；`render/canvas.mbt` 增加 `blit_image_1to1`/`blit_image_copy`/不透明圆角行段快路径/背景缓存。
- 测试：`cd engine && moon test --target native` → **57 passed / 0 failed**；host e2e `spikes/window/run_e2e.sh` → **146/146**；Phase 0 回归 114/114。详见 `docs/phase1-window-input.md`、`host/README.md`、`spikes/window/README.md`。
- 已知限制：文本仍为位图 ASCII（M2 文本栈）；CSS 3D 仍为 `.tilt-card` 映射（M4 通用合成）；无 resize/HiDPI/IME；hover 33–45 ms/帧、动画 30–32 ms/帧 @1280×880（M4 冲刺 60 fps）。

## M2 完成状态（2026-12-18）

- **文本**：`hn:os/text` ABI v0.3 宿主实现（`host/hn_text_macos.c`，CoreText；stub 非 macOS）；`engine/text` 纯逻辑解码；`cmd/engine/shaper.mbt` shape/glyph 缓存 + `draw_text_run` + `measure_text_styled`（不可用回退 8×12 位图）。默认 `sans/system → PingFang SC`、`monospace → Menlo`、`serif → Times New Roman`；weight≥600 bold、italic trait（PingFang 无 italic 时 regular）。
- **布局**：`StyleView` 新增文本/flex/inline/box-sizing 字段；`measure_text` 改为 `(String, StyleView) -> TextMetrics`；`Layout` 新增 `text_runs`/`inline_boxes`；`engine/layout/inline.mbt` 实现 IFC（换行/硬断/nowrap/pre/br/空白折叠/行高/基线/text-align/嵌套 InlineBox/inline-block 原子盒子）；flex grow、auto 高度、inline-block 块化；`hit.mbt` inline 片段命中。**26 个 layout/hit 测试**。
- **PNG**：`render/png.mbt` `Image::from_png`（8-bit 全色彩类型 + tRNS + 过滤 0–4 + zlib；17 render tests；12/12 真实资产逐字节一致）。
- **绘制/样式**：C99 `hn-theme` 主题+BASE_CSS 注入（dark/light）；同名 sidecar CSS + `<link>`；`box-sizing`（content-box 默认）；多 stop 线性渐变；box-shadow/边框/background-image url/object-fit/opacity；`<hn-mesh>`/`<hn-scene>` 保留。
- **测试**：`cd engine && moon test --target native` → **89 passed**；`spikes/window/run_e2e.sh` 146/146；`spikes/phase0/run_e2e.sh` 114/114；`spikes/parity` 10 例对等报告（严格 + 文本感知阈值）。详见 `docs/phase1-text-layout.md`。
- **已知缺口**：BiDi/竖排/letter-spacing、pre-wrap、inline 上下 padding、flex-shrink/wrap、百分比/最小最大尺寸、border 计入 content-box、shadow/圆角/背景图近似、表单/GIF/Lottie 未做；C99 文本口径（单 FreeType face、整数 advance、无 shaping）与本引擎 CoreText 的差异导致文本页像素差（见报告 §5）。
- **构建提示**：`host/build.sh` 在 MoonBit native 构建前 `touch host/moonbit/shim.c`（MoonBit 只跟踪 shim.c，不跟踪其 `#include` 的 C 文件；否则会缓存旧 host）。


## M4 纯 wasm 文本栈（起步）

- `engine/font`（纯 MoonBit）：`Font::parse` 解析 TTF/OTF/TTC(first face) 的 `head/hhea/maxp/hmtx/cmap(0/4/12)`，提供 `units_per_em/ascent/descent/line_gap/glyph_id/advance/measure`；`glyph_points`/`raster_glyph` 支持 glyf 简单/复合轮廓（XY 偏移/scale/2x2）、二次贝塞尔线性化 + 4×4 超采样 alpha 位图（Arial `'A'`/`É` 测试）；`kern` format 0 + GPOS PairPos format 1/2（`kern` feature）kerning（Arial/Noto 测试）；CFF/OTF Type2 charstring + subrs + 曲线展平（非 CID STIXGeneral + CID Noto CJK 子集测试）；GSUB `liga/rlig` 连字（STIX f+i→fi）；native 8 tests。**已 opt-in 接入引擎**：`<meta name="hn-font" content="Arial.ttf">` → 字体字节走 app.asset，度量/光栅/绘制不调用宿主 text（`demos/font-wasm/`）；`<meta name="hn-text" content="wasm|host">` 显式开关；`hn-text=wasm` 无 `hn-font` 时用内置默认字体（host `@default-400/700` → `assets/fonts/NotoSansSC-{Regular,Bold}.ttf`，OFL 子集；按字重选择）；`demos/font-wasm/gate.py` 门禁 20/20；**默认即 wasm 文本**（内置 Noto 子集；`hn-text=host` 可回宿主 CoreText/Stub）；字形光栅为扫描线 span 积分。**尚未** CFF、复合点对齐、整形/kerning、fallback、CJK 字体。见 `docs/phase2-text-stack.md`。
