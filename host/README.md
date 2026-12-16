# host/ — Phase 0 薄宿主（Wasmtime + WASI + `hn:os`）

状态：**Phase 0 可用**（headless → PNG/PPM）。已验证：MoonBit wasm guest、真实 `engine.wasm`（占位）、
MoonBit native 入口（`main.mbt` → C shim → libwasmtime.a）。真窗/输入/网络不在本轮范围。
方案：`docs/migration-moonbit-wasi.md` v0.5；ABI：`engine/README.md`；实测报告：`docs/phase0-host-spike.md`。

## 文件

| 路径 | 作用 |
|---|---|
| `hn_host.c` | 宿主实现：加载 wasm、配置 WASI、注册 `hn:os` 导入、调用 `_start`、校验 RGBA 帧、写 PNG（libpng）/PPM（P6）、计时/基准。可独立编译，也可被 C shim `#include`（`-DHN_HOST_NO_MAIN`）。 |
| `build.sh` | 构建 C 宿主 `build/hn-host` + MoonBit native 宿主 `build/hn-host-mb`（`--no-mb` 只构建 C）。 |
| `moonbit/` | MoonBit native 入口：`main.mbt` 调 `hn_host_entry()`；`shim.c` include `../hn_host.c` 并从 OS 读 argv；`moon.pkg` 用 `native-stub` + `link.native` 链接 libwasmtime.a / libpng。 |
| `build/` | 构建产物（gitignore）：`hn-host`、`hn-host-mb`。 |

## 依赖（macOS / Homebrew）

- `wasmtime` 48.0.2（`/opt/homebrew/opt/wasmtime`：`include/` + `lib/libwasmtime.a`）
  **注意**：48.0.2 有已知 CVE（见 `docs/phase0-host-spike.md` §0 / §8.1），建议升级到 48.0.11 / 51.0.1 后重跑
  `spikes/phase0/run_e2e.sh`；本轮验证用的是本机 48.0.2。
- `libpng` 1.6.x（`/opt/homebrew/opt/libpng`；PNG 输出用 libpng simplified API，RGBA8 非预乘直通）。
- `cc`（Apple clang）、`moon 0.1.20261104`（仅构建 MoonBit native 入口需要）。

`host/moonbit/moon.pkg` 里的 include/link 路径写成 Homebrew 的稳定 `opt/` 符号链接；若前缀不同，
`build.sh` 会提示并跳过 MoonBit native 构建（C 宿主仍可构建）。

## 构建

```bash
host/build.sh              # 从零重跑约 1.5s：C host + MoonBit native host
host/build.sh --no-mb      # 只构建 C host
```

从零验证（已跑过）：`rm -rf host/build host/moonbit/_build && host/build.sh` → 产出
`host/build/hn-host`（22,618,360 bytes）与 `host/build/hn-host-mb`（22,714,584 bytes），随后
`spikes/phase0/run_e2e.sh --no-build` 114/114 通过。

## 用法

```bash
# 1) spike guest → 960x600 PNG
host/build/hn-host \
  --wasm spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm \
  --page spikes/phase0/app/page.html \
  --out spikes/phase0/out/phase0.png --bench

# 2) 真实 engine（省略 --wasm 时默认找 engine/_build/wasm/release/build/cmd/engine/engine.wasm）
host/build/hn-host --page demos/pseudo3d/showcase.html --out out/engine.png --width 640 --height 360 --bench

# 3) 行内 HTML（无需临时文件）；app 根目录用 --app-root 指定
host/build/hn-host --wasm spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm \
  --html '<h1>inline</h1>' --app-root spikes/phase0/app --out spikes/phase0/out/html.png

# 4) MoonBit native 宿主（同一 CLI / 同一 C 实现）
host/build/hn-host-mb --page demos/pseudo3d/showcase.html --out out/engine-mb.png --width 640 --height 360 --bench
```

参数：

| 参数 | 说明 |
|---|---|
| `--page <file>` | 页面 HTML 文件，经 `hn:os/app.page` 提供给 guest；`app.asset` 根目录默认为其所在目录。 |
| `--html <string>` | 行内页面 HTML（与 `--page` 二选一）；此时 `app.asset` 根目录默认为 `--app-root` 或 cwd。 |
| `--wasm <file>` | guest wasm；缺省依次在 cwd、可执行文件上 1–3 级目录找 `engine/_build/wasm/release/build/cmd/engine/engine.wasm`。 |
| `--app-root <dir>` | `hn:os/app.asset` 根目录（覆盖默认）。 |
| `--out <file>` | 输出图像：`.ppm` 结尾写 P6 PPM，其余写 PNG（libpng，RGBA8）。可选；不给则只校验/计时。 |
| `--width <n>` / `--height <n>` | 视口尺寸，经 `hn:os/app.width()/height()` 传给 guest，并用于校验 `present` 帧尺寸；默认 960×600。 |
| `--frames <n>` | 接受 n 帧后 `event.poll` 返回 quit（默认 1）；只把最后一帧写盘。 |
| `--timeout-ms <n>` | 墙钟预算（默认 15000，0 关闭）；在 `present`/`poll` 里检查，超出后返回超时错误或 quit。 |
| `--bench` | 向 stdout 打印细分计时/计数（`[bench] ...`）；宿主日志仍在 stderr。 |
| `--headless` | Phase 0 恒为 headless（保留参数用于 CLI 兼容）。 |
| `--verbose` | 打印每次 `hn:os` 调用（含 asset 解析路径/字节数/fnv）。 |
| `--help` | 用法。 |

## `hn:os` Phase 0 ABI（host 侧实现）

| import | wasm 签名 | 宿主语义 |
|---|---|---|
| `hn:os/app` `page` | `(out_ptr, out_cap) -> i32` | 拷贝 `min(cap, len)` 字节到 guest 线性内存，返回**完整长度**；负值错误（-4 缓冲非法）。缓冲不足时 guest 按返回值扩容重试。 |
| `hn:os/app` `asset` | `(name_ptr, name_len, out_ptr, out_cap) -> i32` | 相对 app 根读文件，返回完整长度，拷贝 `min(cap, len)`；`-1` 不存在、`-2` 路径越界/非法（绝对路径、含 `..`、symlink 逃逸、NUL）、`-3` IO/非常规文件、`-4` 缓冲非法。 |
| `hn:os/app` `width` / `height` | `() -> i32` | 返回 `--width`/`--height`（默认 960×600）。 |
| `hn:os/diag` `log` | `(ptr, len) -> ()` | UTF-8 字节写到 stderr，前缀 `[guest] `，必要时补换行。 |
| `hn:os/frame` `present` | `(w, h, rgba_ptr, rgba_len) -> i32` | 校验 `rgba_len == w*h*4`、`w/h` 与视口一致、指针范围；接受则拷贝到宿主帧缓冲（RGBA8 非预乘）并返回 0。错误：`-4` 缓冲非法、`-5` 尺寸/长度非法、`-6` 与视口不符、`-7` OOM、`-8` 超时。 |
| `hn:os/time` `now_ms` | `() -> i64` | 自宿主启动起的单调毫秒（`CLOCK_MONOTONIC`）。 |
| `hn:os/event` `poll` | `(timeout_ms) -> i32` | 已接受 `--frames` 帧或墙钟预算耗尽 → `1`（quit）；否则 headless 无输入事件：`timeout_ms > 0` 时最多睡 `min(timeout_ms, 1000)` ms 后返回 `0`，`0` 立即返回 `0`。 |

其它行为：

- **WASI**：`wasi_config_inherit_stdout/stderr`，不继承 stdin、不 preopen 目录、不开放网络。`println` 在 MoonBit
  `--target wasm` 下走 `wasi_snapshot_preview1.fd_write`，已验证可用；`@env`/`@env.args()` 在 wasm 下走
  `__moonbit_fs_unstable.*`，Wasmtime 无此模块，**不可用**。
- **asset 安全**：拒绝绝对路径 / 任意 `..` 段 / 内嵌 NUL；`realpath` 后必须仍在 app 根目录内（防 symlink 逃逸）；
  目标必须是普通文件；单文件上限 64 MiB。
- **帧校验**：严格校验视口（`--width/--height`）；guest 应通过 `hn:os/app.width()/height()` 取视口。
- **写盘**：只写最后一帧（`--frames N` 时）；PNG 用 libpng simplified API，PPM 为 P6。

## 退出码

| code | 含义 |
|---|---|
| 0 | 成功（有帧则已写 `--out`；无 `--out` 时仅校验/计时） |
| 1 | 宿主/运行时错误：文件读失败、wasm 加载/实例化失败、`_start` trap、写图失败 |
| 2 | 用法错误：参数缺失/冲突、非法尺寸、找不到默认 engine.wasm |
| 3 | guest 正常退出但**没有提交有效帧**（`--out` 时不出图）；如 `bad_frame`/无帧探针 |

## 测试与基准

```bash
spikes/phase0/run_e2e.sh          # 构建 host + guests，然后 114 项端到端断言
spikes/phase0/run_e2e.sh --no-build
spikes/phase0/bench.sh            # 冷启动/RSS/帧传输基准 → spikes/phase0/out/bench.json
```

`run_e2e.sh` 覆盖：guest→PNG 全像素校验、page/asset/frame 的 fnv 字节一致、grow-retry 契约、`..`/绝对路径/
symlink 拒绝、MoonBit native 宿主 PNG 逐字节一致、`--html`/`--frames`/`--width`/PPM/超时、WASI stdout、
trap（退出 1 + backtrace）、坏帧错误码（-5/-6）、CLI 错误路径、engine 占位产物（page+asset+present）。
实测数字见 `docs/phase0-host-spike.md`。

## 限制（Phase 0）

- 仅 headless；真窗（Cocoa）、输入事件、`event.poll` 输入载荷、vsync 未实现（`--window` 未提供）。
- 超时保护只在 `present`/`poll` 被调用时生效；若 guest 在纯计算循环里不调用二者，宿主不会硬中断
  （可后续启用 Wasmtime fuel/epoch，本轮未做）。
- 无热重载/watch；page 在启动时一次性读入；asset 整文件读入（上限 64 MiB，无流式/区间读）。
- 无 WASI fs preopen/network/env/argv 透传；guest 视口走 `width()/height()`，不依赖 argv/env。
- 单线程、单实例；trap 后直接退出（不做实例重启/错误覆盖层）。
- `host/moonbit/moon.pkg` 的 native 链接路径为 Homebrew `opt/` 硬编码；非 Homebrew 前缀需手改。
- 宿主 C 文件里 `_NSGetArgc` 读 argv 仅 macOS（MoonBit native 入口）；C 宿主本身基本可移植（PNG/wasmtime 均为 C API）。
- Wasmtime 48.0.2 有已知 CVE，仅用于本轮验证；升级/锁定版本见报告。
