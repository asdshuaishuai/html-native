# Phase 0 宿主 + wasm/WASI 基座可行性实测

> 状态：**实测完成，结论 go**（Phase 0 基座可行）· 日期：2026-12-16/17（Asia/Shanghai）· 分支：`feat/moonbit-wasm-engine`
> 范围：`host/`、`spikes/phase0/`、本文档；未改 `engine/` 其他包、`docs/migration-moonbit-wasi.md` 或 C99 源码。
> 方案：`docs/migration-moonbit-wasi.md` v0.5；ABI：`engine/README.md`（本轮按 lead 确认增补 `hn:os/app width()/height()` 与 grow-retry 语义）。

## 0. 一页结论

**结论：go。** "MoonBit wasm 引擎 + WASI preview1 + `hn:os` 自定义导入 + Wasmtime C API 薄宿主" 这条基座已端到端跑通；
**MoonBit native 宿主**（`main.mbt` → C shim → libwasmtime.a）也已实测可行，Phase 0 不需要 Rust shim。

| 验证项 | 结果 | 证据 |
|---|---|---|
| MoonBit `--target wasm` guest → Wasmtime 48.0.2 → `_start` | ✅ | guest 12,289 B；engine 占位 13,120 B 均正常执行 |
| WASI preview1（`fd_write`） | ✅ | `println` 探针两行输出到宿主 stdout；`wasi_config_inherit_stdout/stderr` |
| `hn:os` 8 个导入（page/asset/width/height/log/present/now_ms/poll） | ✅ | 全部回调按 `engine/README.md` 实现；`--bench` 计数 + `--verbose` 调用轨迹 |
| RGBA8 帧 → PNG（libpng）/ PPM（P6） | ✅ | 960×600 PNG 4,052 B；`verify_png.py` 校验全部 576,000 像素与 guest 公式一致 |
| 帧传输字节一致 | ✅ | 帧 FNV `0xa8bbebca814162d5`：期望值 = guest 日志 = host 日志；PNG 可打开（`read_image` 目视确认） |
| app.page / app.asset grow-retry（cap=16/4 探针 → 全长重试） | ✅ | guest `page bytes=305`、`hello.txt bytes=27`；engine page 6,107 B、asset 950,415 B |
| asset 路径安全（`..` / 绝对路径 / symlink 逃逸） | ✅ | `../page.html`、`/etc/passwd`、`sub/../hello.txt`、`evil-link.txt` 均 `-2`；缺失 `-1` |
| trap 处理 + 退出码 | ✅ | 越界写 → `_start trapped (code=9)` + wasm backtrace；退出 1；无图落盘 |
| 坏帧校验（`rgba_len == w*h*4`、视口、0 尺寸） | ✅ | 返回 `-5`/`-6`；host 退出 3、不出图 |
| MoonBit native 宿主 | ✅ | `host/build/hn-host-mb` 22,714,584 B；与 C 宿主 PNG **逐字节相同**；trap/用法错误退出码正确 |
| 真实 `engine.wasm`（占位） | ✅ | page+asset 加载、`present` 640×360、PNG 1,876 B；C/MB 宿主产出相同 |
| 冷启动 / RSS / 体积 | ✅ 可接受（见 §5） | 960×600 冷进程 wall 中位 34.6 ms（C）/ 36.3 ms（MB）；RSS 18.4 MiB；宿主 21.57 MiB（静态 wasmtime） |
| 端到端自动验收 | ✅ | `spikes/phase0/run_e2e.sh`：**114 passed, 0 failed**；从零构建 host 1.47 s 后可重跑通过 |

**主要代价/限制（先摆出来）**：
1. 宿主 21.57 MiB，几乎全是静态 `libwasmtime.a`（31.5 MiB）；动态链接对照产物仅 54 KiB + 21.5 MiB dylib。是否接受该体积需要拍板。
2. 本机 Wasmtime **48.0.2 有已知 CVE**（团队已确认；本文未联网复核编号），建议升级 **48.0.11 / 51.0.1** 后重跑 e2e/bench；本轮只用 48.0.2 验证。
3. 本轮**仅 headless**：真窗（Cocoa）、输入事件/`event.poll` 输入载荷、vsync、硬超时中断未做；Phase 0 出口的"真窗 + 点击/关闭"仍需下一小步。
4. 真实渲染性能（软光栅/文本栈）不在本题范围；engine 目前是渐变占位（run 2.4–3.7 ms，随共享机器负载），真实页面需重测。

---

## 1. 环境与工具链

| 项 | 实测值 |
|---|---|
| 平台 | macOS 27.4（build 26D5036g），arm64 |
| 编译器 | Apple clang 21.0.0（`cc`） |
| MoonBit | `moon 0.1.20261104 (940aa18 2026-11-04)` |
| Wasmtime | `wasmtime 48.0.2 (e9f1ea232 2026-09-10)`；`/opt/homebrew/opt/wasmtime/{include,lib}`；`libwasmtime.a` 33,057,056 B |
| wasm-tools | 1.264.0（检查 import/export 用） |
| libpng | 1.6.59（`/opt/homebrew/opt/libpng`） |
| 分支 | `feat/moonbit-wasm-engine`（未 commit；由 lead 统一提交） |

产物位置：宿主 `host/build/`、spike 产物 `spikes/phase0/_build/` 与 `spikes/phase0/out/`（均 gitignore）。

## 2. 交付物

| 路径 | 说明 |
|---|---|
| `host/hn_host.c`（1,193 行） | 宿主实现：Wasmtime C API 加载/实例化、WASI 配置、`hn:os` 8 个导入、帧校验、libpng/PPM 输出、计时/计数。可独立 `main`，也可 `-DHN_HOST_NO_MAIN` 被 shim include。 |
| `host/build.sh` | 从零构建 C 宿主 + MoonBit native 宿主（`--no-mb` 只建 C）。 |
| `host/moonbit/` | `main.mbt`（MoonBit 入口）、`shim.c`（`_NSGetArgc/_NSGetArgv` + include `hn_host.c`）、`moon.pkg`（`native-stub` + `link.native` 链接 wasmtime/libpng）、`moon.mod`。 |
| `host/README.md` | 构建/用法/ABI 实现/退出码/限制。 |
| `spikes/phase0/cmd/guest/main.mbt` | 主探针：page/asset/log/now_ms/width/height/poll/present 全链 + 确定性渐变+矩形帧。 |
| `spikes/phase0/cmd/bad_frame/` | 非法帧探针（`-5`/`-6`、退出 3）。 |
| `spikes/phase0/cmd/trap/` | 故意 trap 探针（退出 1）。 |
| `spikes/phase0/cmd/wasi_probe/` | `println` → WASI `fd_write` 探针。 |
| `spikes/phase0/app/` | 测试 app 根：`page.html`（305 B）、`hello.txt`（27 B）、`sub/nested.txt`（13 B）。 |
| `spikes/phase0/verify_png.py` | PNG/PPM 尺寸/RGBA/全像素校验（`guest`）/结构校验（`structure`）。 |
| `spikes/phase0/verify_e2e.py` | 114 项端到端断言。 |
| `spikes/phase0/run_e2e.sh`、`build.sh`、`bench.py`、`bench.sh`、`README.md` | 一键构建/验收/基准。 |
| `docs/phase0-host-spike.md` | 本文。 |

## 3. 复现命令

```bash
# 0) 前置：brew install wasmtime libpng（本机已有 wasmtime 48.0.2、libpng 1.6.59）

# 1) 构建宿主（C host + MoonBit native host；从零约 1.5s）
host/build.sh
# 产物：host/build/hn-host (22,618,360 B)、host/build/hn-host-mb (22,714,584 B)

# 2) 构建 spike guests（MoonBit wasm）
spikes/phase0/build.sh
# 产物：spikes/phase0/_build/wasm/release/build/cmd/{guest,bad_frame,trap,wasi_probe}/*.wasm

# 3) 端到端验收（114 项；--no-build 跳过构建）
spikes/phase0/run_e2e.sh
# 期望末尾：== RESULT: 114 passed, 0 failed, 0 skipped / PASS

# 4) 基准（冷进程 / RSS / 帧传输；输出 spikes/phase0/out/bench.json）
spikes/phase0/bench.sh

# 5) 手工复现：MoonBit guest → 960×600 PNG
host/build/hn-host \
  --wasm spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm \
  --page spikes/phase0/app/page.html \
  --out spikes/phase0/out/phase0.png --bench --verbose
python3 spikes/phase0/verify_png.py spikes/phase0/out/phase0.png --width 960 --height 600
# 目视：spikes/phase0/out/phase0.png（蓝→红/绿的渐变 + 左上黄橙色矩形；说明见 §7）

# 6) 手工复现：真实 engine（--wasm 省略时默认解析 engine/_build/.../engine.wasm）
host/build/hn-host --page demos/pseudo3d/showcase.html \
  --out spikes/phase0/out/engine.png --width 640 --height 360 --bench
# 或 lead 的命令（显式 --wasm）：
host/build/hn-host --page demos/pseudo3d/showcase.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out spikes/phase0/out/engine.png --width 640 --height 360

# 7) MoonBit native 宿主跑同一 guest（输出与 C 宿主逐字节相同）
host/build/hn-host-mb --wasm spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm \
  --page spikes/phase0/app/page.html --out spikes/phase0/out/phase0-mb.png --bench
```

**从零重跑验证（已实测）**：`rm -rf host/build host/moonbit/_build && host/build.sh` → 1.47 s real，两个产物大小与之前完全一致；
随后 `spikes/phase0/run_e2e.sh --no-build` → 114/114 通过。

## 4. ABI 实现与验证

### 4.1 实现的导入（与 `engine/README.md` 一致）

`wasm-tools print` 确认 guest 导入：`hn:os/app {page, asset, width, height}`、`hn:os/diag log`、`hn:os/frame present`、
`hn:os/time now_ms`、`hn:os/event poll`，以及 `wasi_snapshot_preview1.fd_write`；导出 `memory` + `_start`。
engine 占位导入：`time.now_ms`、`app.asset`、`app.page`、`frame.present`、`diag.log`、`app.height`、`app.width`、`fd_write`。

| import（module.name） | wasm 签名 | host 语义 / 错误码 |
|---|---|---|
| `hn:os/app.page` | `(i32,i32)->i32` | 拷贝 `min(cap,len)` 到 guest 线性内存，返回**完整长度**；`-4` 缓冲非法。 |
| `hn:os/app.asset` | `(i32,i32,i32,i32)->i32` | 相对 app 根读文件；返回完整长度、拷贝 `min(cap,len)`；`-1` 不存在 / `-2` 越界或非法 / `-3` IO / `-4` 缓冲非法。 |
| `hn:os/app.width` / `.height` | `()->i32` | 返回 `--width` / `--height`（默认 960×600）。**本轮按 lead 确认增补**；engine 已使用。 |
| `hn:os/diag.log` | `(i32,i32)->()` | UTF-8 写 stderr，前缀 `[guest] `，必要时补换行；坏缓冲 → trap。 |
| `hn:os/frame.present` | `(i32,i32,i32,i32)->i32` | 校验 `w/h`、`rgba_len==w*h*4`、指针范围、与视口一致；接受则拷贝 RGBA8 到宿主帧缓冲并返回 0；`-4` 缓冲 / `-5` 尺寸或长度 / `-6` 视口不符 / `-7` OOM / `-8` 超时。 |
| `hn:os/time.now_ms` | `()->i64` | 自宿主启动起的单调毫秒（`CLOCK_MONOTONIC`，非 epoch）。 |
| `hn:os/event.poll` | `(i32)->i32` | 已接受 `--frames` 帧或墙钟预算耗尽 → `1`；否则 headless 无输入：`timeout_ms>0` 时睡 `min(timeout_ms,1000)` ms，`0` 立即返回 `0`。 |

Wasmtime 回调里通过 `wasmtime_caller_export_get(caller, "memory", 6, ...)` + `wasmtime_caller_context` +
`wasmtime_memory_data` 取内存；**每次回调重新取**（不跨调用缓存，兼容 memory.grow）。所有指针/长度按线性内存
大小做无溢出范围检查。所有 import module/name 长度用 `strlen` 传给 `wasmtime_linker_define_func`。

### 4.2 缓冲 grow-retry（按 lead 确认的契约）

`app.page` / `app.asset` 在 `out_cap` 不足时**不报错**：返回完整长度、只拷贝前 `out_cap` 字节；guest 按返回值扩容重试。
实测证据（`--verbose`）：

```
[hn:os] app.page(out=13640, cap=16) -> len=305 (copied 16)
[hn:os] app.page(out=13640, cap=305) -> len=305 (copied 305)
[hn:os] app.asset("hello.txt") -> .../app/hello.txt (27 bytes, copied 4, fnv=0x76e0eac6fe98d139)
[hn:os] app.asset("hello.txt") -> .../app/hello.txt (27 bytes, copied 27, fnv=0x76e0eac6fe98d139)
```

真实 engine 也走同一契约：`app.page(out=..., cap=16384) -> len=6107 (copied 6107)`；
`app.asset("assets/card.ppm") cap=32768 -> len=950415 (copied 32768)`，再以 `cap=950415` 重试成功。
（engine 的 page 探针 cap=16384 大于 6107，故一次成功；页面更大时按契约扩容重试。）

### 4.3 asset 解析与安全

- 根：`--app-root` > `--page` 所在目录 > cwd；启动时 `realpath`。
- 拒绝：空名、绝对路径、>4096 字节、内嵌 NUL、任何 `..` 段。
- 防 symlink 逃逸：`realpath(候选)` 后必须仍在 app 根内（前缀按目录边界判断）；必须是普通文件；单文件上限 64 MiB。
- 实测：`../page.html` → -2；`/etc/passwd` → -2；`sub/../hello.txt` → -2；`app/evil-link.txt -> /etc/passwd` 时 → -2，
  删除链接后 → -1；`missing.txt` → -1；`hello.txt`/`sub/nested.txt` 正常读取且 fnv 与磁盘一致。

### 4.4 帧校验与写盘

- 严格校验：`w,h ∈ (0, 8192]`；`rgba_len == w*h*4`（int64 计算）；`ptr+len` 在线性内存内；`(w,h)` 必须等于 `--width/--height`。
- 违反：记录 stderr 并返回负码（guest 可处理）；host 不替换帧；若 guest 最终没有有效帧 → 退出 **3**、不写图。
- 接受：拷贝到宿主帧缓冲（RGBA8 非预乘，直通 libpng `PNG_FORMAT_RGBA`）；记录 fnv；`--frames N` 接受 N 帧后 `poll` 返回 quit；
  **只写最后一帧**（headless 语义）。
- 写盘：`--out *.png` → libpng simplified API（`png_image_write_to_file`）；`--out *.ppm` → P6。不写 `--out` 时只校验/计时。

实测坏帧（`cmd/bad_frame`，视口 960×600）：

```
[hn:os] frame.present: frame 16x16 does not match viewport 960x600 (--width/--height)  -> rc=-6
[hn:os] frame.present: rgba_len mismatch for 960x600: got 100, want 2304000             -> rc=-5
[hn:os] frame.present: bad dimensions 0x0                                               -> rc=-5
[host] guest exited without presenting a frame (present calls=3, errors=3)              -> exit 3
```

### 4.5 WASI 与 guest 语言限制（实测修正）

- `wasi_config_inherit_stdout/stderr`；不继承 stdin、不 preopen fs、不开放网络、不设 argv/env。
  `println` 探针（2,723 B wasm，仅 import `wasi_snapshot_preview1.fd_write`）两行均出现在宿主 stdout；无帧 → 退出 3。
- **修正此前假设**：moon 0.1.20261104 `--target wasm` 可执行包里 `println` 走 **WASI `fd_write`**（不是 spectest/moonrun；本轮只测 `--target wasm`，`wasm-gc` 未测）；宿主继承 stdout 即可看到。
- `@env` / `@env.args()` 在 wasm 目标会 import `__moonbit_fs_unstable.{args_get,get_env_var,...}`，Wasmtime 无此模块，
  **不可用**（因此视口走 `hn:os/app.width()/height()`，不依赖列/环境变量）。确认 lead 的"guest 不要用 `@env`"。
- guest 日志走 `hn:os/diag.log`；guest 里没有用 C FFI（wasm 目标无 `extern "C"`）；`FixedArray[Byte]` 经 `#borrow` 传指针，
  `#unsafe_skip_stub_check` 声明自定义导入；`Unit` 返回 → 无 result；`Int64` → i64。
- `time.now_ms` 是相对宿主启动的单调毫秒；**没有** C99 的确定性时钟（`HN_CLOCK`/`--advance`）/动画时钟，Phase 1 若要 golden 需补。

## 5. 实测数据

> 方法：每个样本是**全新宿主进程**（`/usr/bin/time -l` 包裹）；每配置 2 次 warmup 丢弃、10 次采样（30 帧配置 5 次）。
> wall 用 Python `perf_counter` 包住进程启动（含 fork/exec + 进程启动 + JIT + 运行 + 写图）；RSS 取 `maximum resident set size`
> （macOS 为 bytes）；in-host 细分来自宿主 `--bench` stdout。**OS 页缓存是热的（未 drop）**，JIT 每次都重新编译。
> 数据取自最后一轮 `spikes/phase0/bench.json`（`spikes/phase0/bench.sh` 可重跑）。

### 5.1 体积

| 产物 | 字节 | 说明 |
|---|---:|---|
| `guest.wasm` | 12,289 | spike guest（8 个 hn:os 导入 + fd_write；含渐变/矩形渲染、fnv、字符串） |
| `bad_frame.wasm` | 6,858 | 坏帧探针 |
| `trap.wasm` | 2,613 | trap 探针（无导入） |
| `wasi_probe.wasm` | 2,723 | 仅 `fd_write` |
| `engine.wasm` | **13,120** | 真实 engine 占位（2026-12-17 00:09 构建；page+asset+渐变帧） |
| `host/build/hn-host` | **22,618,360**（21.57 MiB） | C 宿主；静态链 `libwasmtime.a`（33,057,056 B）+ libpng/shared |
| `host/build/hn-host-mb` | **22,714,584**（21.66 MiB） | MoonBit native 入口 + 同一 C shim + 静态 `libwasmtime.a`（+约 0.1 MB） |
| `/tmp/hn-host-dyn`（对照，未纳入 build.sh） | **55,128**（0.05 MiB） | 动态链 `libwasmtime.dylib`（22,559,920 B）+ rpath；运行通过；总占用 ≈ 21.5 MiB |
| `phase0-c.png` / `phase0.png`（960×600 RGBA） | 4,052 | guest 渐变+矩形（sha256 前 16 位 `3ab860d45d284b64`） |
| `phase0.ppm`（960×600 P6） | 1,728,015 | 1.65 MiB |
| `engine.png`（640×360 RGBA） | 1,876 | 占位渐变 |
| `engine-960x600.png`（960×600） | 3,794 | 占位渐变 |
| `out/bench.json` | ~100 KB | 原始样本 + 统计 |

**体积结论**：wasm 侧极小（10 KB 量级）；体积几乎全在宿主里的 Wasmtime。静态链接 21.6 MiB（单文件、无运行时依赖），
动态链接 54 KiB + 21.5 MiB dylib（需 rpath/安装）；是否接受/选择哪一种需拍板（见 §8）。

### 5.2 冷启动与 RSS

| 配置 | n | wall 中位 ms（min–max） | in-host total | JIT compile | instantiate | run | 写图 | max RSS 中位 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| C 宿主 + guest 960×600 → PNG | 10 | **34.61**（33.41–36.14） | 29.05 | 3.01 | 0.05 | 14.95 | 10.10 | **18.46 MiB** |
| MoonBit 宿主 + guest 960×600 → PNG | 10 | **36.25**（35.38–39.04） | 30.19 | 3.17 | 0.06 | 15.66 | 10.42 | **18.27 MiB** |
| C 宿主 + guest 960×600 → PPM | 10 | 25.75（24.10–30.06） | 19.83 | 3.37 | 0.06 | 14.91 | 0.59 | 19.64 MiB |
| C 宿主 + guest 960×600 ×30 帧 → PNG | 5 | 507.85（488.69–564.66） | 502.26 | 3.46 | 0.07 | 486.97 | 11.28 | 18.33 MiB |
| C 宿主 + engine 640×360 → PNG | 10 | **23.12**（20.59–26.34） | 14.87 | 4.06 | 0.08 | 3.71 | 5.46 | **17.45 MiB** |
| MoonBit 宿主 + engine 640×360 → PNG | 10 | 23.46（20.66–27.27） | 14.21 | 3.60 | 0.08 | 3.39 | 5.02 | 17.48 MiB |
| C 宿主 `--help`（启动基线） | 10 | 8.50（7.04–11.23） | — | — | — | — | — | 1.52 MiB |
| MoonBit 宿主 `--help`（启动基线） | 10 | 8.12（6.67–10.69） | — | — | — | — | — | 1.56 MiB |

- 单位：ms / MiB；in-host 列为中位数；wall 含进程启动，所以 wall ≈ 启动基线 + in-host + 清理/退出开销。
- **共享机器噪声**：团队并发构建/其它 agent 跑基准时，偶发 70–300 ms 离群样本，`--help` 启动基线也曾在 4.7–8.5 ms 间波动。
  四轮 bench 的 guest 960×600 wall 中位数在 34.3–36.9 ms（C）/ 34.0–42.9 ms（MB），engine 640×360 在 16.3–23.1 ms，
  `--help` 在 4.7–8.5 ms；RSS 稳定（±0.5 MiB）。表中为最后一轮（`out/bench.json`）；做预算判断建议在空闲时重跑 `bench.sh`。
- `--help` 不创建 wasmtime engine，RSS 1.5 MiB 只是进程+动态库；跑最小 wasm（wasi_probe/bad_frame，未入表）时 RSS ≈ 11.5–12.6 MiB，
  说明 Wasmtime engine/store/JIT 约 11–12 MiB，帧路径（960×600）再 +~6 MiB（guest 线性内存 2.3 MB + 宿主帧缓冲 2.3 MB +
  libpng 缓冲/堆碎片；RSS 是峰值常驻，含未归还堆页）。
- 对照 C99 基线（来自迁移文档/lead 数据：产物 1.56 MB、常驻 11.7 MB，本轮未重测）：宿主静态体积约 14.5×，RSS 约 1.5×
  （+~6 MiB，几乎全是 Wasmtime 运行时 + 2.3 MB 帧缓冲）。启动 ~35 ms（含 PNG 10 ms）对比 C99 未在本轮同条件复测。

### 5.3 帧传输与图像编码

| 场景 | 帧大小 | 传输/拷贝 | 说明 |
|---|---|---|---|
| 960×600 RGBA | 2,304,000 B/frame | host `present` 拷贝+校验+fnv 中位 **2.36 ms**（C）/ 2.53 ms（MB） | 约 2.30 MB / 2.36 ms ≈ 0.98 GB/s（含 memcpy + host 侧 fnv1a64 + 校验/日志） |
| 960×600 ×30 帧 | 65.92 MiB 总 | host `present` 累计 77.18 ms（**2.57 ms/帧**） | guest 每帧 render 后 present；host 只保留最后一帧 |
| engine 640×360 RGBA | 921,600 B/frame | host `present` 拷贝 **0.99 ms**（C）/ 1.00 ms（MB） | 约 0.9 GB/s |
| PNG 960×600 | 4,052 B | libpng 写盘 **10.10 ms**（C）/ 10.42 ms（MB） | 含 encode + 写文件（简化 PNG：渐变压缩率高） |
| PPM 960×600 | 1,728,015 B | 写盘 **0.59 ms** | P6 直写；bench 用 PPM 可把图像编码从冷启动里剥离 |
| PNG 640×360 | 1,876 B | **5.46 ms**（C）/ 5.02 ms（MB） | engine 占位（低负载轮 3.9 ms） |

- **字节一致**：960×600 帧期望 FNV `0xa8bbebca814162d5`（`expected_guest_frame(960,600)`）== guest 日志
  `fnv1a64=12158570874001253077` == host `frame.present` 日志 `fnv=0xa8bbebca814162d5` == `--bench frame_fnv`；
  e2e 与四轮 bench 中该值保持稳定。PNG 解码后 576,000 像素全部等于公式；PNG 文件 sha256 前 16 位 `3ab860d45d284b64`。
- **多帧节拍**（guest 960×600 ×30 帧）：guest 循环 487 ms/30 = **16.2 ms/帧** —— 其中 host present 2.57 ms/帧；其余是
  guest 侧 MoonBit 渲染（未优化标量循环，首帧 ~8–15 ms、后续 ~4–6 ms）+ guest 自己对 2.3 MB 做 fnv1a64 + 字符串日志。
  这是"探针循环"数字，不是渲染性能结论；真实 engine 接入真实光栅后需重测。
- **engine 占位**（640×360）：page 6,107 B + asset 950,415 B（`assets/card.ppm`，两次读取：探针 32 KiB + 重试全长）+
  渐变 921,600 B 帧，`_start` 总耗时 2.41–3.71 ms（两轮，负载不同）；写 PNG 3.9–5.5 ms；冷进程 wall 16.3–23.1 ms；RSS 17.5–17.8 MiB。

### 5.4 端到端验收（`spikes/phase0/run_e2e.sh`）

**114 passed, 0 failed, 0 skipped**。覆盖：
- A：guest→C 宿主→PNG（960×600，`--verbose`）：page/asset/frame 的 fnv 三方一致、grow-retry、5 个路径拒绝/缺失探针、
  `event.poll` quit、`--bench` 计数（page=2、asset=9、width=1、height=1、poll=1、present_bytes=2304000）、全像素 PNG 校验。
- B：MoonBit native 宿主同 guest → PNG **逐字节相同**；`--help` 退出 0；用法错误退出 2。
- C：`--html` 行内 page（25 B）fnv 一致；D：`--frames 5`（5 帧、present_bytes=11,520,000、最后一帧 PNG）；
  E：`--width 320 --height 200`（guest 取 viewport、frame fnv 一致、全像素校验）；F：PPM（头/大小/全像素）；
  G：WASI stdout；H：trap（C/MB 均退出 1、code=9、backtrace、不出图）；I：坏帧 `-6/-5/-5`、退出 3、不出图；
  J：CLI 用法/缺失文件错误码；K：`--frames 1000 --timeout-ms 250`（墙钟 273 ms、guest 22 帧后停、日志标注）；
  L：真实 engine（默认 wasm 路径解析、page 6,107 B、asset 950,415 B、640×360 帧、PNG 结构、C/MB 输出相同、默认 960×600）。

### 5.5 错误/trap 实测摘录

```
# trap guest（C 与 MoonBit 宿主相同）
[host] _start trapped (code=9): error while executing at wasm backtrace:
    0:    0x6ca - hn/spike-phase0/cmd/trap@0.1.0!<wasm function 19>
    1:    0x993 - hn/spike-phase0/cmd/trap@0.1.0!<wasm function 26>
Caused by:
    wasm trap: wasm `unreachable` instruction executed
→ exit 1；不写图

# 无帧 guest（wasi_probe）
→ exit 3；stdout 两行；stderr: "guest exited without presenting a frame (present calls=0, errors=0)"

# timeout（e2e 配置：--frames 1000 --timeout-ms 250）
[hn:os] frame.present: wall-clock budget 250 ms exceeded   # 或 event.poll 先触发 quit
[guest] guest: exit frames=22 elapsed_ms=298
[host] note: wall-clock budget 250 ms was hit (guest kept running until poll/present returned quit)
→ exit 0（已有有效帧），e2e 实测 wall 273 ms
```

## 6. MoonBit native 宿主结果

**结论：可行，已做通；Phase 0 可以采用 MoonBit native 入口 + C shim（无需 Rust shim）。**

### 6.1 做法

- `host/moonbit/main.mbt`：`extern "C" fn hn_host_entry() -> Int32 = "hn_host_entry"`；`main` 调它，非零时 `@env.exit(rc)`。
- `host/moonbit/shim.c`：`#define HN_HOST_NO_MAIN` 后 `#include "../hn_host.c"`；macOS 用 `_NSGetArgc/_NSGetArgv` 读进程 argv，
  调 `hn_host_main(argc, argv)`。这样 MoonBit 侧不需要把 `Array[String]` 编组进 C。
- `host/moonbit/moon.pkg`：

```moonbit
pkgtype(kind: "executable")
import { "moonbitlang/core/env" }
options(
  "native-stub": [ "shim.c" ],
  link: {
    "native": {
      "stub-cc-flags": "-I/opt/homebrew/opt/wasmtime/include -I/opt/homebrew/opt/libpng/include/libpng16",
      "cc-link-flags": "/opt/homebrew/opt/wasmtime/lib/libwasmtime.a -L/opt/homebrew/opt/libpng/lib -lpng16 -lz -lpthread -ldl -lm",
    },
  },
)
```

- 构建：`host/build.sh` → `(cd moonbit && moon build --target native --release)` → 产物
  `host/moonbit/_build/native/release/build/host.exe`，复制为 `host/build/hn-host-mb`。
- 关键点：`native-stub` 编译 C 时需要 `stub-cc-flags` 加 wasmtime/libpng 的 include（`cc-link-flags` 只作用于链接）；
  `cc-link-flags` 里直接写 `libwasmtime.a` 全路径（若用 `-L ... -lwasmtime`，链接器会优先选 `.dylib`）；`-lm` 重复告警无害。

### 6.2 结果对比（C 宿主 vs MoonBit native 宿主）

| 项 | C 宿主 `hn-host` | MoonBit native `hn-host-mb` |
|---|---|---|
| 构建 | 1.47 s（含 MB 一起从零构建） | 同左；33 tasks；`moon build --target native --release` |
| 二进制大小 | 22,618,360 B（21.57 MiB） | 22,714,584 B（21.66 MiB，+0.1 MB） |
| `--help` 启动 | wall 中位 8.50 ms（低负载轮 4.73）/ RSS 1.52 MiB | wall 中位 8.12 ms（低负载轮 4.65）/ RSS 1.56 MiB |
| guest 960×600 PNG | wall 中位 34.61 ms / RSS 18.46 MiB | wall 中位 36.25 ms / RSS 18.27 MiB |
| engine 640×360 PNG | wall 中位 23.12 ms（低负载轮 16.31）/ RSS 17.45 MiB | wall 中位 23.46 ms（低负载轮 17.42）/ RSS 17.48 MiB |
| PNG 输出 | 4,052 B / sha256 `3ab860d4…` | **逐字节相同** |
| engine PNG 输出 | 1,876 B | **逐字节相同** |
| trap → 退出码 | 1 + 相同 backtrace | 1 + 相同 backtrace（`@env.exit` 生效） |
| 用法错误 → 退出码 | 2 | 2（`@env.exit(2)` 生效） |
| `--help` | 0 | 0 |

### 6.3 MoonBit 工具链实测要点

- `--target native` 可执行 + `native-stub` + `link.native` 链接静态 `libwasmtime.a` 与 `-lpng16`：**可行**（`moon 0.1.20261104`）。
- `@env` 在 native 正常；在 wasm 不可用（见 §4.5）。
- `--target wasm` 下 `println` → WASI `fd_write`（可用）；`println` 不引入 spectest。
- 其他踩坑：`FixedArray::make(n, 0)` 会推断成 `FixedArray[Int]`，Byte 零值用 `b'\x00'`；多行字符串拼接 `+` 要放行尾；
  `255.to_byte()` 需写 `b'\xff'` 或 `(255).to_byte()`；`@utf8.encode()` 用于 String(UTF-16)→UTF-8 边界。
- 局限：MoonBit native 的 `main` 拿不到 `argc/argv` 的 C 形态（`@env.args()` 是 MoonBit 数组），本 spike 用 macOS
  `_NSGetArgc/_NSGetArgv` 绕过；Linux 的 MoonBit native 入口需要换 `/proc/self/cmdline` 或 C `main` 包装（未做）。

## 7. 视觉/证据

- `spikes/phase0/out/phase0-c.png`（960×600，e2e 产出；与手工命令的 `phase0.png`、MoonBit 宿主的 `phase0-mb.png` 字节相同，
  sha256 前 16 位 `3ab860d45d284b64`）：左→右红增、上→下绿增、蓝=96 的渐变，左上 `[120,360)×[75,225)` 黄橙矩形
  （255,200,40）；`verify_png.py --mode guest` 全像素通过；`read_image` 目视确认。当前 `out/` 已被 e2e 清理重建，
  手工命令 `--out spikes/phase0/out/phase0.png` 可随时再生成同图。
- `spikes/phase0/out/engine-c.png`（640×360，e2e 产出；手工命令写 `engine.png`）：engine 占位渐变（`x*255/w`, `y*255/h`, b=180），仅结构校验（非全像素）。
- 关键日志（guest、`--verbose`）见 §4.2/§5.5；`spikes/phase0/out/bench.json` 保存全部原始样本。

## 8. 未决问题与建议

### 8.1 需要 lead/团队拍板

1. **Wasmtime 版本与 CVE**：48.0.2 有已知 CVE（团队已核实；此处未复核编号）。建议升级 **48.0.11 或 51.0.1** 并 pin，
   升级后重跑 `run_e2e.sh` + `bench.sh`（C API 兼容性预计无变）。本轮所有数字均来自 48.0.2。
2. **宿主体积策略**：静态 `libwasmtime.a` → 单文件 21.57 MiB；动态 dylib → 54 KiB + 21.5 MiB 依赖（未纳入 build.sh）。
   若接受 22 MB 单文件，保持现状；若要做小发行包/共享库，改 `build.sh` 链接 `-lwasmtime` + rpath 并评估安装方式；
   后续可再对比 wasmi（体积/启动）但不在本轮。
3. **真窗与输入（Phase 0 出口）**：当前 `--window` 未实现。建议下一步加 macOS Cocoa 窗口：`present` 上屏、`event.poll`
   阻塞取事件（close/指针/键盘/滚轮/焦点/resize）；headless 保持 `--frames`/超时语义。`hn:os/event.poll` 需要从
   "返回 0/1" 扩展为带事件载荷（或新增 `hn:os/input`），ABI 需 lead 定稿并同步 engine/README。
4. **硬超时/失控 guest**：目前只在 `present`/`poll` 回调里检查墙钟预算；若 guest 进入不调用二者的纯计算死循环，宿主会挂住。
   建议启用 Wasmtime fuel 或 epoch 中断（`wasmtime_config_consume_fuel_set`/`epoch_interruption_set` + 看门狗线程），
   或先约定"引擎主循环必须周期性 poll/present"。

### 8.2 ABI / 工程建议（供 engine/README 下一版）

5. **错误码写进契约**（当前仅本文/host README）：`app.page/asset`：`-1` 不存在、`-2` 拒绝/非法、`-3` IO、`-4` 坏缓冲；
   `frame.present`：`-4` 坏缓冲、`-5` 尺寸/长度、`-6` 视口不符、`-7` OOM、`-8` 超时。lead 更新 engine/README 时可直接采用。
6. **present 语义**：headless 下只保留/写最后一帧；`--frames N` 仅用于多帧 bench/动画循环测试。若将来需要逐帧落盘/视频，
   可加 `--out-dir` 或 `--every-frame`（本轮未做，保持简单）。
7. **asset 读取代价**：每次 `app.asset` 调用宿主都重新读文件（无缓存）；grow-retry 会让大文件读两遍（engine 的 card.ppm 950 KB
   读了 2 次）。Phase 1 建议：engine 侧一次拿全长再读，或宿主加小 LRU/stat 缓存，或引入 `hn:os/fs` 句柄式 API（流式/区间）。
8. **`time.now_ms`**：相对宿主启动的单调毫秒；C99 的确定性时钟（`HN_CLOCK`/`--advance`）尚未提供，golden/动画测试若要
   可复现需加 `--clock`/`--advance`。
9. **`event.poll` timeout 语义**：headless 下 `timeout>0` 最多睡 `min(timeout,1000)` ms 以周期性检查预算；大 timeout 被截断，
   窗口模式下应改为真正阻塞。本轮 engine 占位不调用 poll；spike guest 用 `poll(0)`。
10. **trap 恢复**：当前 trap → 退出 1（满足 Phase 0 可观测）；v0.5 提到"trap 捕获并可重启实例/错误覆盖层"，需在 Phase 1
    决定 host 是否循环重建 store/instance（本轮不做）。

### 8.3 仍需用真实 engine 验证/重测

11. **真实渲染性能**：当前 engine 是渐变占位（13 KB、run 2.4–3.7 ms）；软光栅/文本/布局接入后重跑 `bench.sh`，关注 JIT compile、
    run_ms、每帧 present 拷贝（2.3 MB @960×600 ≈ 2.3 ms，60fps 预算 16.7 ms 内需评估）与 RSS（帧越大越吃内存）。
12. **启动/内存门禁**：与 C99 基线（1.56 MB 产物 / 11.7 MB 常驻，迁移文档数据）对比时，需同条件重测；本轮新基线：
    静态宿主 21.57 MiB、RSS 18.4 MiB（960×600）、冷进程 wall 34.6 ms（低负载轮）。
13. **跨平台**：C 宿主逻辑基本可移植（PNG/Wasmtime C API；`_NSGetExecutablePath` 有 Linux 回退），但 MoonBit native 入口的 argv
    读取仅 macOS；`moon.pkg` 的 Homebrew 路径为硬编码。Linux/Windows 宿主未验证；`libpng` 依赖需在平台侧解决。
14. **多窗口/多实例**：一窗一 store/instance 还是共享；未测试；窗口 flags（transparent/frameless/click-through）等 Phase 2。
15. **热重载/watch**：未做；page 启动时一次性读入；可后续在宿主 watch 文件 → 重新实例化或触发重载。
16. **安全面**：Wasmtime 沙箱 + 宿主线性内存范围校验 + asset 根约束是本轮已做；但 host 无法验证 guest 对象真实边界
    （只能验证 ptr+len 在线性内存内），这是 ABI 固有限制；字体/媒体解码器/网络（Phase 2）是后续攻击面。

## 9. 关键结论（给 lead 一句话版）

> **wasm+WASI 作为引擎基座、MoonBit 作为引擎构建语言：Phase 0 验证通过，go。** 8 个 `hn:os` 导入 + WASI fd_write +
> RGBA→PNG + 字节一致帧传输 + 路径安全 + trap/坏帧错误路径 + 真实 engine 占位加载全部跑通；MoonBit native 宿主
> （C shim + 静态 libwasmtime.a）也可用，PNG 与 C 宿主逐字节相同。代价是宿主 21.57 MiB（几乎全是 Wasmtime）、
> RSS ~18 MiB、冷启动 ~35 ms（960×600 含 PNG 10 ms；engine 占位 16–23 ms）；Wasmtime 48.0.2 需升级 48.0.11/51.0.1。
> 下一小步：真窗 + 输入事件（需扩展 event ABI）、硬超时、升级 Wasmtime，以及接入真实渲染后重跑基准。

---

*附：复现入口 `spikes/phase0/run_e2e.sh`（114 项）、`spikes/phase0/bench.sh`（→ `out/bench.json`）、`host/build.sh`；
宿主契约与限制见 `host/README.md`。*
