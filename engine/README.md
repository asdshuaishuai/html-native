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
