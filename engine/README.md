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

## `hn:os` Phase 0 最小 ABI（host 与 guest 必须一致）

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
