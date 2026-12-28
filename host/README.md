# host/ — 薄宿主（Wasmtime + WASI + `hn:os` ABI v0.2 + macOS 真窗）

状态：**Phase 0 + M1 可用**。headless → PNG/PPM（Phase 0）；`--events` 合成事件脚本；
`--window` macOS 真窗（Cocoa，纯 C + ObjC runtime，不要求 `.m`）。已验证：MoonBit wasm guest、
真实 `engine.wasm`（headless 与真窗）、MoonBit native 入口（`main.mbt` → C shim → libwasmtime.a）。
方案：`docs/migration-moonbit-wasi.md` v0.5；ABI：`engine/README.md`（"`hn:os` ABI v0.2" 为权威契约）；
Phase 0 实测报告：`docs/phase0-host-spike.md`；M1 验收：`spikes/window/README.md`。

## 文件

| 路径 | 作用 |
|---|---|
| `hn_host.c` | 宿主实现：加载 wasm、配置 WASI、注册 `hn:os` 导入、调用 `_start`、校验 RGBA 帧、写 PNG（libpng）/PPM（P6）、计时/基准；M1：交互模式、`--events` 脚本时间线、256 项事件队列、`event.next`、窗口生命周期与 `--out` 末帧。可独立编译，也可被 C shim `#include`（`-DHN_HOST_NO_MAIN`）。 |
| `hn_window.h` | M1 原生窗口后端接口（不透明单窗 + `hn_event_t` 事件 / `HN_EV_*` / `HN_WIN_FLAG_*` / `HN_EVENT_QUEUE_CAP=256`）；`hnp_key`/`hnp_cursor` 直接包含 `platform/hn_platform.h`（单源）。 |
| `hn_window_macos.c` | M1 macOS 真窗后端：Cocoa/AppKit via ObjC runtime（`objc_msgSend` + 运行期子类；链接 `-framework Cocoa -framework QuartzCore -framework CoreGraphics`）；NSWindow/NSView、RGBA→预乘 BGRA→CGImage、鼠标/键盘/滚轮/焦点/关窗/拖拽、`nextEventMatchingMask:…:sendEvent:` 泵（不 `[NSApp run]`）。 |
| `hn_window_stub.c` | 非 macOS/无窗口后端：`hn_window_supported()==0`，`open` 返回 `-1`（headless `--events` 仍可用）。 |
| `hn_window_macos.c`（无感 NSPanel） | `hn-surface=popup\|layer` 与 `hn-glass` 默认走 `NSPanel`（`NSWindowStyleMaskNonactivatingPanel`、`becomesKeyOnlyIfNeeded`、`floatingPanel`），只 `orderFrontRegardless` 不上屏激活，不抢键盘焦点/不改变前台 App；`hn-activate="1"` 可退回普通激活窗口，`hn-activate="0"` 可让普通窗口也无感出现。 |
| `hn_platform_os.h` | **平台 OS 服务抽象接口**：`hn_os_mem_used_mb`/`hn_os_mem_total_mb`（内存）、`hn_os_battery_pct`（电量）、`hn_os_clip_set`/`hn_os_clip_get`（剪贴板）、`hn_os_open_url`（打开链接）、`hn_os_notify`（系统通知）。通用宿主 `hn_host.c` 只调用这层抽象，不含任何 macOS 命令/API。、`hn_os_self_exe_path`（可执行文件真实路径，用于定位随包 wasm/字体）、`hn_os_rss_kb`（峰值 RSS）。通用宿主 `hn_host.c` 已无任何 `#ifdef __APPLE__`。 |
| `hn_platform_os_macos.c` | macOS 实现：`sysctlbyname` 内存统计、`pmset` 电量、`pbcopy/pbpaste` 剪贴板、`/usr/bin/open` 打开 URL、`osascript` 通知（含 AppleScript 转义与 `pclose_pipe` 的 `ECHILD` 容错）。 |
| `hn_platform_os_stub.c` | 可移植空实现（非 macOS / `HN_FORCE_STUB=1`）：各服务返回不可用，`sys://` 对应路由返回 documented unavailable 片段；引擎与 `hn:os` ABI 保持完全一致。 |
| `build.sh` | 构建 C 宿主 `build/hn-host` + MoonBit native 宿主 `build/hn-host-mb`（`--no-mb` 只构建 C）；macOS 上自动链接窗口后端、平台 OS 实现与三个 framework，其他平台链接 stub（`HN_FORCE_STUB=1` 可在 macOS 上强制走可移植 stub 路径）。 |
| `moonbit/` | MoonBit native 入口：`main.mbt` 调 `hn_host_entry()`；`shim.c` include `../hn_host.c` 与 `../hn_window_macos.c`（非 Apple 为 stub）并从 OS 读 argv；`moon.pkg` 用 `native-stub` + `link.native` 链接 libwasmtime.a / libpng / 三个 framework。 |
| `build/` | 构建产物（gitignore）：`hn-host`、`hn-host-mb`。 |

## 依赖（macOS / Homebrew）

- `wasmtime` 48.0.2（`/opt/homebrew/opt/wasmtime`：`include/` + `lib/libwasmtime.a`）
  **注意**：48.0.2 有已知 CVE（见 `docs/phase0-host-spike.md` §0 / §8.1），建议升级到 48.0.11 / 51.0.1 后重跑
  `spikes/phase0/run_e2e.sh`；本轮验证用的是本机 48.0.2。
- `libpng` 1.6.x（`/opt/homebrew/opt/libpng`；PNG 输出用 libpng simplified API，RGBA8 非预乘直通）。
- `cc`（Apple clang）、`moon 0.1.20261104`（仅构建 MoonBit native 入口需要）。
- M1 真窗：macOS SDK（`objc/runtime.h`、`objc/message.h`、`CoreGraphics/CoreGraphics.h` + 三个 framework）；不需要 `.m` 文件/ObjC 编译模式。

`host/moonbit/moon.pkg` 里的 include/link 路径写成 Homebrew 的稳定 `opt/` 符号链接；若前缀不同，
`build.sh` 会提示并跳过 MoonBit native 构建（C 宿主仍可构建）。

## 构建

```bash
host/build.sh              # 从零重跑约 1.5s：C host + MoonBit native host（macOS 含真窗后端）
host/build.sh --no-mb      # 只构建 C host
```

从零验证（M1 实测）：`rm -rf host/build host/moonbit/_build && host/build.sh` →
`[build] C host -> build/hn-host (… window=hn_window_macos.c)`、`[build] MoonBit native host -> build/hn-host-mb`，
产出 `host/build/hn-host`（22,654,504 bytes）与 `host/build/hn-host-mb`（22,751,784 bytes），约 1.5 s。
随后 `spikes/phase0/run_e2e.sh --no-build` 114/114 通过、`spikes/window/run_e2e.sh --no-build` 146/146 通过
（详见「M1 验证记录」）。

## 用法

```bash
# 1) spike guest → 960x600 PNG（Phase 0，无 --window/--events：一帧/bench 语义不变）
host/build/hn-host \
  --wasm spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm \
  --page spikes/phase0/app/page.html \
  --out spikes/phase0/out/phase0.png --bench

# 2) 真实 engine（省略 --wasm 时默认找 engine/_build/wasm/release/build/cmd/engine/engine.wasm）
host/build/hn-host --page demos/pseudo3d/showcase.html --out out/engine.png --width 640 --height 360 --bench

# 3) 行内 HTML（无需临时文件）；app 根目录用 --app-root 指定
host/build/hn-host --wasm spikes/phase0/_build/wasm/release/build/cmd/guest/guest.wasm \
  --html '<h1>inline</h1>' --app-root spikes/phase0/app --out spikes/phase0/out/html.png

# 4) MoonBit native 宿主（同一 CLI / 同一 C 实现 / 同一真窗后端）
host/build/hn-host-mb --page demos/pseudo3d/showcase.html --out out/engine-mb.png --width 640 --height 360 --bench

# 5) M1: headless 合成事件（不需要 GUI）：move 343 311 → wait 100 → close
#    真实 engine 的 hover 重绘：2 帧、fnv 变化、末帧写 --out
printf 'move 343 311\nwait 100\nclose\n' > /tmp/hover.txt
host/build/hn-host --page demos/pseudo3d/showcase.html --events /tmp/hover.txt \
  --out out/engine-hover.png --width 1280 --height 880 --timeout-ms 8000 --bench

# 6) M1: 真窗 + 合成事件（脚本驱动一次真窗验收）
host/build/hn-host --page demos/pseudo3d/showcase.html --window --events /tmp/hover.txt \
  --out out/engine-window.png --width 1280 --height 880 --timeout-ms 8000 --bench

# 7) M1: 真窗 + 人工交互（无 --events；窗口保持到用户关闭；--timeout-ms 0 关闭硬预算）
host/build/hn-host --page demos/pseudo3d/interactive.html --window --timeout-ms 0
host/build/hn-host --wasm spikes/window/_build/wasm/release/build/cmd/event_guest/event_guest.wasm \
  --page spikes/window/pages/event_guest.txt --window --timeout-ms 0
```

参数：

| 参数 | 说明 |
|---|---|
| `--page <file>` | 页面 HTML 文件，经 `hn:os/app.page` 提供给 guest；`app.asset` 根目录默认为其所在目录。 |
| `--html <string>` | 行内页面 HTML（与 `--page` 二选一）；此时 `app.asset` 根目录默认为 `--app-root` 或 cwd。 |
| `--wasm <file>` | guest wasm；缺省依次在 cwd、可执行文件上 1–3 级目录找 `engine/_build/wasm/release/build/cmd/engine/engine.wasm`。 |
| `--app-root <dir>` | `hn:os/app.asset` 根目录（覆盖默认）。 |
| `--out <file>` | 输出图像：`.ppm` 结尾写 P6 PPM，其余写 PNG（libpng，RGBA8）。可选；不给则只校验/计时。headless 与 `--events`/`--window` 交互模式都写**最后接受的帧**（guest 退出后落盘；没有有效帧时 rc=3）。 |
| `--width <n>` / `--height <n>` | 视口/初始窗口尺寸，经 `hn:os/app.width()/height()` 传给 guest，并用于校验 `present` 帧尺寸；默认 960×600。`window.open` 成功后以**窗口实际内容尺寸**为准。 |
| `--frames <n>` | 非交互（默认）：接受 n 帧后 `event.poll` 返回 quit，默认 1；只写最后一帧。**交互模式**：默认不限；显式给定 n 时，接受 n 帧后下一次 `event.next` 返回 `-1`（present 仍接受）。`--frames 0` → 用法错误 exit 2。 |
| `--window` | 打开 macOS 原生窗口（交互模式）；需要窗口后端（macOS 有，其他平台为 stub）。 |
| `--events <file>` | 合成事件脚本（交互模式；可单独 headless，也可与 `--window` 组合）；格式见下。脚本错误 → exit 2（含 `file:line`）。 |
| `--timeout-ms <n>` | 墙钟硬预算（默认 15000，`0` 关闭）。headless：`present`/`poll` 超时返回错误或 quit；交互：`event.next` 预算耗尽返回 `-1`（`event.poll` 返回 `1`）；窗口保持到用户关闭时请传 `--timeout-ms 0`。 |
| `--bench` | 向 stdout 打印细分计时/计数（`[bench] ...`）；宿主日志仍在 stderr。非交互仍打印 `host=headless`；`--window` 打印 `host=window`，并追加 M1 事件计数行。 |
| `--headless` | 保留参数（CLI 兼容）；是否交互由 `--window`/`--events` 决定。 |
| `--verbose` | 打印每次 `hn:os` 调用（asset 解析路径/字节数/fnv、`event.next` 事件包内容等）。 |
| `--help` | 用法。 |

## `hn:os` Phase 0 ABI（host 侧实现，保持不变）

| import | wasm 签名 | 宿主语义 |
|---|---|---|
| `hn:os/app` `page` | `(out_ptr, out_cap) -> i32` | 拷贝 `min(cap, len)` 字节到 guest 线性内存，返回**完整长度**；负值错误（-4 缓冲非法）。缓冲不足时 guest 按返回值扩容重试。 |
| `hn:os/app` `asset` | `(name_ptr, name_len, out_ptr, out_cap) -> i32` | 相对 app 根读文件，返回完整长度，拷贝 `min(cap, len)`；`-1` 不存在、`-2` 路径越界/非法（绝对路径、含 `..`、symlink 逃逸、NUL）、`-3` IO/非常规文件、`-4` 缓冲非法。 |
| `hn:os/app` `width` / `height` | `() -> i32` | 返回视口宽高（默认 960×600）；`window.open` 成功后返回窗口实际内容尺寸。 |
| `hn:os/diag` `log` | `(ptr, len) -> ()` | UTF-8 字节写到 stderr，前缀 `[guest] `，必要时补换行。 |
| `hn:os/frame` `present` | `(w, h, rgba_ptr, rgba_len) -> i32` | 校验 `rgba_len == w*h*4`、`w/h` 与视口一致、指针范围；接受则拷贝到宿主帧缓冲（RGBA8 非预乘）并返回 0；窗口模式下同时呈现到 NSView（失败返回 `-3`）。错误：`-4` 缓冲非法、`-5` 尺寸/长度非法、`-6` 与视口不符、`-7` OOM、`-8` 超时。 |
| `hn:os/time` `now_ms` | `() -> i64` | 自宿主启动起的单调毫秒（`CLOCK_MONOTONIC`）。 |
| `hn:os/event` `poll` | `(timeout_ms) -> i32` | **旧语义保留**：已接受 `--frames` 帧或墙钟预算耗尽 → `1`（quit）；否则 headless 无输入事件：`timeout_ms > 0` 时最多睡 `min(timeout_ms, 1000)` ms 后返回 `0`，`0` 立即返回 `0`。交互模式下额外识别关窗/guest `window.close()`/脚本结束/预算并泵窗口（不投递输入事件；输入归 `event.next`）。 |

其它行为：

- **WASI**：`wasi_config_inherit_stdout/stderr`，不继承 stdin、不 preopen 目录、不开放网络。`println` 在 MoonBit
  `--target wasm` 下走 `wasi_snapshot_preview1.fd_write`，已验证可用；`@env`/`@env.args()` 在 wasm 下走
  `__moonbit_fs_unstable.*`，Wasmtime 无此模块，**不可用**。
- **asset 安全**：拒绝绝对路径 / 任意 `..` 段 / 内嵌 NUL；`realpath` 后必须仍在 app 根目录内（防 symlink 逃逸）；
  目标必须是普通文件；单文件上限 64 MiB。
- **帧校验**：严格校验视口（`--width/--height` 或 `window.open` 后的实际内容尺寸）；guest 应通过
  `hn:os/app.width()/height()` 取视口。
- **写盘**：只写最后一帧；PNG 用 libpng simplified API，PPM 为 P6。

## M1 `hn:os` ABI v0.2（host 侧实现）

> 契约以 `engine/README.md` 的 "`hn:os` ABI v0.2" 为准；以下是 host 实现语义与边界。

| import | wasm 签名 | 宿主语义 |
|---|---|---|
| `hn:os/app` `interactive` | `() -> i32` | `--window` 或 `--events` 启动 → `1`；否则 `0`（one-shot / bench）。 |
| `hn:os/window` `open` | `(title_ptr, title_len, w, h, flags, x, y) -> i32` | `0` 成功；`-1` 无窗口能力（headless `--events`）；`-2` 失败（标题/尺寸非法、已开窗、Cocoa 创建失败）。`x/y=-32768` → 自动居中；否则按屏幕左上原点坐标摆位。成功后将**实际内容尺寸**写回 `app.width/height` 与 present 校验。单窗：重复 open → `-2`。 |
| `hn:os/window` `set_title` | `(ptr, len) -> ()` | 运行期改标题；headless/无窗为 no-op；缓冲非法打印诊断并忽略（不 trap）。 |
| `hn:os/window` `set_click_through` | `(on: i32) -> ()` | 运行期 `setIgnoresMouseEvents:`；无窗 no-op。 |
| `hn:os/window` `cursor` | `(kind: i32) -> ()` | `0` default（arrow）/ `1` pointer（pointingHand）/ `2` text（IBeam）；无窗 no-op。 |
| `hn:os/window` `close` | `() -> ()` | 立即关闭真窗（orderOut/close/release）并置退出请求：下一次 `event.next` 返回 `-1`；无窗时仅置退出请求。 |
| `hn:os/event` `next` | `(out_ptr, out_cap, timeout_ms) -> i32` | `>0` 写入字节数；`0` 超时；`-1` 退出（见下）；`-2` 错误（`out_cap<32` 或缓冲越界，不 trap）。 |

**窗口 flags**（`window.open` 参数；manifest 解析在 engine 侧）：

| 位 | 含义 | host 物化（macOS） |
|---|---|---|
| `0x01` frameless | 无边框 | `styleMask=0`（内容区=窗口）；否则 `Titled\|Closable\|Miniaturizable`（**不** Resizable，固定内容尺寸） |
| `0x02` transparent | 透明窗 | `setOpaque:NO` + `setBackgroundColor:clearColor`；RGBA 预乘后保留 alpha |
| `0x04` click-through | 鼠标穿透 | `setIgnoresMouseEvents:YES` |
| `0x08` always-on-top | 置顶 | `setLevel:NSFloatingWindowLevel(3)` |
| `0x10` no-shadow | 无投影 | `setHasShadow:NO` |
| `0x20` draggable | 内容拖拽移窗 | `setMovableByWindowBackground:YES` + view 内 `mouseDown/mouseDragged/mouseUp` 手动移动窗口（`mouseDownCanMoveWindow=NO`，避免 AppKit 吞 mouseUp） |

**`event.next` 事件包**（小端，32 字节头 + `text_len` 字节 UTF-8）：

| offset | 类型 | 字段 | host 填充 |
|---|---|---|---|
| 0 | i32 | kind | `1`=move `2`=down `3`=up `4`=scroll `5`=key-down `6`=key-up `7`=text `8`=focus-in `9`=focus-out（`10`=resize 预留，未产出） |
| 4 | f32 | x | 内容区 CSS px（左上原点）；指针事件为事件位置；键盘/焦点事件为 0 |
| 8 | f32 | y | 同上，y 向下 |
| 12 | f32 | dx | scroll：像素，**正=右**；其余 0 |
| 16 | f32 | dy | scroll：像素，**正=下**；其余 0 |
| 20 | i32 | key | down/up：按钮 `0`=左 `1`=中 `2`=右；key-down/up：`platform/hn_platform.h` 的 `hnp_key` 数值（如 Esc=1、Return=2、Tab=3、Backspace=4、Delete=5、方向 6–9、F1–F12=14–25、PRINTABLE=26、SPACE=33）；其余 0 |
| 24 | i32 | mods | `1` shift `2` ctrl `4` alt `8` meta/cmd（`HN_MOD_*` 同值） |
| 28 | i32 | text_len | 后随 UTF-8 字节数；move/down/up/scroll/focus 为 0；key-down 的可打印文本随包携带；key-up 为 0 |
| 32 | u8[] | text | `text_len` 字节（无 NUL） |

- host 事件队列上限 **256**（满时丢新事件并计数 `evq_dropped`；脚本事件在队列满时暂缓注入）。
- 单事件文本上限 256 字节；`out_cap` 不足时把 `text_len` 截断到 `out_cap-32` 并**回写实际长度**，返回实际写入字节数；`out_cap<32` 或缓冲越界 → `-2`。
- **kind 7 `text`**：M1 host 不单独产出（可打印字符随 key-down 的 text 字段；保留给后续 IME/commit）。`9=focus-out`、`8=focus-in` 由窗口成为/失去 key window 时产生（锁屏/非激活会话可能不触发）。
- **kind 5/6 键值**：Cocoa keyCode → `hnp_key` 与 `platform/hnp_macos.c` 同一张表；可打印键 key=26（PRINTABLE），空格 key=33（SPACE）并在 key-down 带 `" "`；Ctrl/Cmd 组合不带文本。
- **指针按钮**：Cocoa left→0、other（中键/其它）→1、right→2。
- **scroll**：Cocoa `scrollingDeltaX/Y` 正=上/左 → host 取负（ABI 正=下/右）；非精确滚轮（`hasPreciseScrollingDeltas==NO`）每行 ×16 转像素，精确滚动（触控板）点→CSS px 1:1。
- **flagsChanged**：仅跟踪修饰状态（每个事件自带 `modifierFlags`）；ABI 无 modifier-only 事件，不产出独立包。

**`--events` 脚本格式**（一行一条；`#` 起注释，支持整行/行尾；空行忽略）：

```
move x y
down x y                 # 左键按下（button 0）
up x y                   # 左键抬起
scroll dx dy x y         # dx/dy 为像素（正=右/下），x/y 为坐标
key down|up <key> [mods] # key: hnp 名（escape/esc/return/enter/tab/backspace/delete/left/
                         #   right/up/down/home/end/pageup/pagedown/f1..f12/insert/menu/
                         #   capslock/numlock/scrolllock/pause/space/numpadenter）或单个
                         #   可打印 ASCII 字符（映射 PRINTABLE + text）
                         # mods: 整数位掩码（1/2/4/8）或 shift+ctrl+alt+meta 名
wait ms                  # 相对延时（累加到时间线；0..600000）
close                    # 在该时间点结束事件循环（event.next → -1）
```

**脚本时间线语义**（host 实现）：

- 时间线从**第一次 `event.next`/`event.poll` 调用**开始计时；`wait ms` 累加为每条命令的 `due_ms`；事件到期才注入队列（`wait` 前的事件 due=0，立即可取）。
- 脚本末尾隐含一个 EXIT（时间点=最后一条命令的 due）；`close` 也是 EXIT。即：尾部 `wait 120` 会等到 120 ms 后才退出；没有 `close` 的脚本在事件全部投递完后退出（空脚本首次 `event.next` 即 `-1`）。
- 退出条件（`event.next` → `-1`）：① 窗口关闭请求（关闭按钮 / Esc / ⌘W / ⌘Q）或 guest `window.close()`；② 脚本 EXIT 到期；③ 显式 `--frames N` 已 present N 帧；④ `--timeout-ms` 硬预算耗尽。队列里已有事件时**先出队**（EXIT/关窗在队列排空后生效；帧数上限/硬预算直接 `-1`）。
- `--window --events`：真实事件由 NSApp 泵入队列、脚本事件到期入队，**同一 FIFO 队列**合并。每次 `event.next`：先把到期脚本事件追加到队尾（队列满则暂停）→ 取队首 → 空则泵真实事件（追加队尾）→ 再取。空队列时到期脚本事件先于尚未泵出的真实事件；已入队的真实事件先出。`text`/focus 等真实事件与脚本事件可混合出现。
- **事件顺序示例**（`scripts/headless.txt`）：`move/down/up/scroll/key down a/key up a/key down escape` 全部 due=0 → 按序逐个返回；随后 `wait 40` + `close` → 约 40 ms 后 `-1`。
- **`--out`**：`_start` 正常返回后写最后接受的帧（交互模式同样）；没有有效帧且给了 `--out` → rc=3。
- `--timeout-ms` 默认 15000 在交互模式仍是硬预算（`event.next` 到点直接 `-1`）；需要长期开着真窗时显式传 `--timeout-ms 0`。

## macOS 真窗壳（`hn_window_macos.c`）

- **零 `.m`**：纯 C + `<objc/runtime.h>`/`<objc/message.h>`（`objc_msgSend` + `class_addMethod` 运行期子类 + delegate），链接
  `-framework Cocoa -framework QuartzCore -framework CoreGraphics`；`hnp_key`/`hnp_cursor` 复用 `platform/hn_platform.h`。
- **单窗**：`NSApplication sharedApplication` → `finishLaunching` → `setActivationPolicy:Accessory`（不占 Dock）→
  `NSWindow initWithContentRect:styleMask:backing:defer:` → `NSView` 运行期子类 `HnWindowView` → `makeKeyAndOrderFront:` →
  `activateIgnoringOtherApps:`（+ macOS 14+ `activate`）→ `makeFirstResponder:`。`windowNumber`/标题/可见性/关闭均有 stderr 日志
  （`[hn_window] open …`、`[hn_window] close requested (…)`、`[hn_window] closed (number=…)`）。
- **事件泵（已实测在 wasm host 回调内可行）**：不调用 `[NSApp run]`；`event.next` → `hn_window_pump` 用
  `nextEventMatchingMask:NSEventMaskAny untilDate:inMode:NSDefaultRunLoopMode dequeue:YES` 取事件 + `sendEvent:` 分发
  （AppKit 内部事件 type 13–16 跳过 `sendEvent:`；每泵最多 64 个；每次泵自带 `NSAutoreleasePool`）；`--events` 的 `wait` 就是
  这段等待的上限（由 `event.next` 计算并传给泵）。无需 guest 工作线程/主线程 `[NSApp run]` 回退方案。
- **输入**：view 覆写 `mouseMoved/mouseDragged/mouseDown/mouseUp/rightMouseDown/rightMouseUp/otherMouseDown/otherMouseUp/
  rightMouseDragged/otherMouseDragged/scrollWheel/keyDown/keyUp/flagsChanged/acceptsFirstResponder/acceptsFirstMouse:/
  mouseDownCanMoveWindow`；坐标由 `locationInWindow` 减 view frame 原点再翻转 y（内容区 CSS px，左上原点）。窗口
  `setAcceptsMouseMovedEvents:YES`。
- **拖拽**：`draggable` 时在 view 内追踪左键（`NSEvent.mouseLocation` 屏幕坐标差移动窗口），同时设置 `movableByWindowBackground:YES`；
  `mouseDownCanMoveWindow` 恒 NO，避免 AppKit 自带后台拖拽吞掉 mouseUp/mouseDragged。
- **呈现**：`frame.present` 收到的 RGBA8 非预乘帧 → host 拷贝到帧缓冲 → `hn_window_present` 转 **BGRA8 预乘**
  （`kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little`）→ `CGImageCreate`（数据源=窗口自持稳定缓冲）→
  `drawRect:` 里 `CGContextDrawImage(0,0,w,h)`（unflipped NSView **不翻转**即正确，像素探针验证）→ `setNeedsDisplay` +
  `displayIfNeeded`。透明窗保留 alpha（探针：透明像素 alpha=0、半透明 (255,0,0,128) 预乘落为 (128,0,0,128)）。
- **关窗/退出**：关闭按钮 → delegate `windowShouldClose:` 返回 NO + 置 `close_requested`（让队列排空后再 `-1`）；Esc / ⌘W / ⌘Q →
  先入队 key-down 再置 `close_requested`；guest `window.close()` → 立即关窗 + 置退出请求；guest `_start` 返回/ trap 后 host 兜底
  `hn_window_close()`（orderOut/close/release，无残留窗口/进程）。`--out` 在 guest 退出后写最后帧。
- **坐标/尺寸**：`window.open` 成功后读回 view frame 作为内容尺寸 → `app.width/height` 与 `frame.present` 校验；
  `--width/--height` 只作初始默认。固定内容尺寸（无 Resize）；`x/y=-32768` 居中（`[win center]`），否则屏幕左上坐标（y 向下）换算为
  AppKit 左下原点。
- **MoonBit native host**：`host/moonbit/shim.c` 直接 `#include "../hn_window_macos.c"`；`moon.pkg` 的 `cc-link-flags` 追加三个
  framework；`hn-host-mb` 与 C host 走同一 `hn_host.c`/同一窗口后端（已实测 `--events` 与 `--window --events`）。
- **C host**：`build.sh` 在 Darwin 编译 `hn_host.c + hn_window_macos.c` 并链接三个 framework；其他平台用 `hn_window_stub.c`。

## 退出码

| code | 含义 |
|---|---|
| 0 | 成功（有帧则已写 `--out`；无 `--out` 时仅校验/计时）；交互模式正常退出（关窗 / 脚本结束 / `--frames` 达到 / 预算到点）也是 0 |
| 1 | 宿主/运行时错误：文件读失败、wasm 加载/实例化失败、`_start` trap、写图失败 |
| 2 | 用法错误：参数缺失/冲突、非法尺寸、找不到默认 engine.wasm、`--events` 脚本错误（含 `file:line`）、`--frames 0` |
| 3 | guest 正常退出但**没有提交有效帧**（`--out` 时不出图）；如 `bad_frame`/无帧探针 |

## 测试与基准

```bash
spikes/window/run_e2e.sh              # M1：构建 host + event_guest + cocoa_probe → 146 项断言 → phase0 回归
spikes/window/run_e2e.sh --no-build   # 复用已构建产物
spikes/phase0/run_e2e.sh              # 构建 host + Phase 0 guests，然后旧 ABI 端到端断言
spikes/phase0/run_e2e.sh --no-build
spikes/phase0/bench.sh                # 冷启动/RSS/帧传输基准 → spikes/phase0/out/bench.json
```

`spikes/phase0/run_e2e.sh` 覆盖：guest→PNG 全像素校验、page/asset/frame 的 fnv 字节一致、grow-retry 契约、`..`/绝对路径/
symlink 拒绝、MoonBit native 宿主 PNG 逐字节一致、`--html`/`--frames`/`--width`/PPM/超时、WASI stdout、
trap（退出 1 + backtrace）、坏帧错误码（-5/-6）、CLI 错误路径、engine 产物（page+asset+present）。
`spikes/window/verify_e2e.py` 覆盖：`cocoa_probe`（窗口/像素/输入/关窗 61 项）、headless one-shot、`--events`
（事件包字段/顺序/时间线/`--frames`/尾 wait/空脚本/末帧像素/CLI 错误）、`--window --events` 真窗冒烟（titled +
透明/无边框 + `--timeout-ms` 退出）。详见 `spikes/window/README.md`。

## M1 验证记录（2026-12-17，本机 macOS 26 arm64）

| 项 | 命令 | 结果 |
|---|---|---|
| 从零构建 | `rm -rf host/build host/moonbit/_build && host/build.sh` | 通过，约 1.5 s；`build/hn-host` 22,654,504 B（`window=hn_window_macos.c`）、`build/hn-host-mb` 22,751,784 B |
| M1 e2e | `spikes/window/run_e2e.sh --no-build --no-phase0` | **146 passed, 0 failed, 0 skipped**（含 cocoa_probe **61/61**、headless `--events`、`--frames 3`、timing、尾 wait/空脚本、CLI 错误、真窗 titled/透明/timeout 冒烟） |
| Phase 0 回归 | `spikes/phase0/run_e2e.sh --no-build` | **114 passed, 0 failed, 0 skipped**（旧 guest A–K 全绿；L 段 4 项占位日志断言已更新为新 engine 日志/资产 trace；MoonBit host 与 C host PNG 逐字节一致） |
| 全量 | `spikes/window/run_e2e.sh`（含构建 + 上述两项） | 通过，约 6 s |
| 真实 engine headless hover | `hn-host --page demos/pseudo3d/showcase.html --events /tmp/hover.txt --width 1280 --height 880 --out … --bench`（`move 343 311 / wait 100 / close`） | exit 0；`frames=2`；present fnv `0x4e73c7f0907cb6c1 → 0xdc865356b71ec8c8`（hover 重绘）；PNG 1280×880 |
| 真实 engine 真窗 | 同上加 `--window` | `[hn_window] open title="Neb / Pseudo 3D Baseline" content=1280x880 flags=0x21 style=0 visible=1`；2 帧上屏；`[hn_window] closed`；`--out` PNG 与 headless 版**逐字节相同** |
| MoonBit native host | `hn-host-mb --wasm event_guest.wasm --page … --events scripts/headless.txt`；加 `--window --events scripts/window_smoke.txt` | headless：7 事件/8 帧/exit 0；真窗：`[hn_window] open … content=480x320 flags=0x00 style=7 visible=1`、7 事件/8 帧、`[hn_window] closed`、exit 0 |
| WindowServer 证据 | `cocoa_probe` 经 `CGWindowListCopyWindowInfo` | titled 窗 onscreen=1 layer=0 frame 320×232（内容 200+标题栏）；无边框+置顶窗 onscreen=1 layer=3 bounds 320×200；`kCGWindowName` 为标题 |
| 锁屏会话限制 | `nsapp isActive / isKeyWindow`；`CGEventPost`；`screencapture -x` | 本机桌面为锁屏/仅壁纸：`isActive=0`、`isKeyWindow=0`（`activateIgnoringOtherApps:` / `[NSApp activate]` / System Events 均无法激活）；`CGEventPost` 不投递；`screencapture` 只拍到空桌面。故 **OS 级真实鼠标/键盘**需在解锁桌面人工验收；`cocoa_probe` 经真实 NSApp 泵 + 合成 `NSEvent`（`postEvent:`/`sendEvent:`/view 回调）覆盖同一路径。 |

### 人工验收步骤（解锁桌面后）

1. **真窗 + 脚本驱动**（自动关闭，写末帧）：
   ```bash
   printf 'move 343 311\nwait 100\nclose\n' > /tmp/hover.txt
   host/build/hn-host --page demos/pseudo3d/showcase.html --window --events /tmp/hover.txt \
     --out /tmp/window-hover.png --width 1280 --height 880 --timeout-ms 0
   ```
   预期：桌面出现无边框 1280×880 窗口（标题 "Neb / Pseudo 3D Baseline"，`[hn_window] open … style=0`）；鼠标在 (343,311)
   处对应元素出现 hover 高亮；约 100 ms 后脚本 close → 窗口消失、进程退出 0、`/tmp/window-hover.png` 写出且与 headless
   同脚本输出逐字节一致。
2. **人工交互（event_guest，titled 窗带关闭按钮）**：
   ```bash
   host/build/hn-host --wasm spikes/window/_build/wasm/release/build/cmd/event_guest/event_guest.wasm \
     --page spikes/window/pages/event_guest.txt --window --timeout-ms 0 --verbose
   ```
   预期：出现 640×400 标题栏窗口 "hn event guest"；移动鼠标 → 24×24 标记跟随（`event #… kind=1 x=… y=…`）；按下/抬起 → 标记变红/绿
   （`kind=2/3 key=0`）；滚轮 → `kind=4 dx/dy`；按键 → `kind=5/6`（可打印键带 `text="…"`，Ctrl/Cmd 不带文本）；
   点击关闭按钮 → `[hn_window] close requested (close-button)` → `event.next -> -1` → `[hn_window] closed`、退出 0；
   重新打开后按 **Esc** → `close requested (esc)` 退出；再开按 **⌘W** → `close requested (cmd-w)` 退出；再开按 **⌘Q** → `(cmd-q)` 退出。
3. **透明 + 无边框 + 置顶窗**：
   ```bash
   host/build/hn-host --wasm spikes/window/_build/wasm/release/build/cmd/event_guest/event_guest.wasm \
     --page spikes/window/pages/event_guest_transparent.txt --window --timeout-ms 0 --verbose
   ```
   预期：无标题栏、背景透明（只看到计数器块与鼠标标记）；“桌面/下层窗口”应透过透明区可见；鼠标进入/点击仍送达；Esc/⌘W 关闭。
4. **真实 engine 人工交互**：
   ```bash
   host/build/hn-host --page demos/pseudo3d/interactive.html --window --timeout-ms 0
   ```
   预期：无边框 1280×880 窗口；hover/点击触发重绘（`--verbose` 可见 `event.next -> kind=1/2/3`）；Esc/⌘W 关闭退出。
   注：engine manifest 默认 `hn-draggable=true` → 在内容上按住拖动会移动窗口（而非产生拖拽交互）；需要元素拖拽的页面请设
   `<meta name="hn-draggable" content="false">`。

## 限制与已知边界

**Phase 0 遗留**

- 超时保护只在 `present`/`poll`/`event.next` 被调用时生效；若 guest 在纯计算循环里不调用它们，宿主不会硬中断
  （可后续启用 Wasmtime fuel/epoch，本轮未做）。
- 无热重载/watch；page 在启动时一次性读入；asset 整文件读入（上限 64 MiB，无流式/区间读）。
- 无 WASI fs preopen/network/env/argv 透传；guest 视口走 `width()/height()`，不依赖 argv/env。
- 单线程、单实例；trap 后直接退出（不做实例重启/错误覆盖层）。
- `host/moonbit/moon.pkg` 的 native 链接路径为 Homebrew `opt/` 硬编码；非 Homebrew 前缀需手改。
- 宿主 C 文件里 `_NSGetArgc` 读 argv 仅 macOS（MoonBit native 入口）；C 宿主本身基本可移植（PNG/wasmtime 均为 C API）。
- Wasmtime 48.0.2 有已知 CVE，仅用于本轮验证；升级/锁定版本见报告。

**M1 已知边界**

- **单窗/固定尺寸**：每进程一个窗口；重复 `window.open` → `-2`；无 Resize（titled 窗也无 Resizable 位），guest 无法运行期改内容尺寸。
- **1x 内容帧 + Retina**：`frame.present` 只接受 `app.width × app.height`（1x CSS px）帧；窗口在 Retina 上由 CoreGraphics 把 1x 位图放大到
  backing（模糊，无 HiDPI 渲染路径/无 scale 事件）；`backingScaleFactor` 未暴露。
- **透明/预乘**：guest 提交 RGBA8 **非预乘**；host 转 BGRA8 预乘给 CGImage（半透明像素按 alpha 预乘后落盘到 `--out` 的仍是 guest 的原始 RGBA）；
  透明窗的阴影/点击穿透行为受系统逐像素路由影响（穿透用 `ignoresMouseEvents`，不是逐像素 hitTest）。
- **拖拽**：`draggable=1` 时左键在内容上拖动会移动窗口，期间 `mouseDragged` 坐标相对窗口近似不动；如需元素拖拽请设 `hn-draggable=false`。
  `mouseDownCanMoveWindow` 恒 NO（拖拽由 view 内实现），`setMovableByWindowBackground:` 仅作意图声明。
- **输入边界**：`flagsChanged` 不产出独立事件；`text` kind=7 未产出（可打印文本随 key-down）；无 IME/输入法组合（M1）；无鼠标进入/离开事件、无
  resize 事件（预留 kind=10）；`otherMouseDown` 统一映射为 button 1；滚轮符号/非精确 ×16 为约定（见上）；锁屏/非激活会话下 `focus-in/out` 不触发。
- **键映射**：沿用 `platform/hnp_macos.c` 的 mac 虚拟键码表；未知键码按 PRINTABLE 处理（`characters` 非空时带文本）。
- **关闭键**：Esc / ⌘W / ⌘Q 仅在窗口为 key window（应用激活）时由系统投递；无主菜单，⌘Q 由 view keyDown 处理；`windowShouldClose:` 返回 NO
  延迟关闭（队列排空后 `-1`，由 host 退出时关窗）。
- **事件队列**：256 项；满时真实事件丢弃并计数（`evq_dropped`），脚本事件暂缓注入。`--events` 时间线以首次 `event.next`/`poll` 为起点
  （guest 启动/初始化耗时不计入 wait）。
- **`--timeout-ms` 默认 15000**：交互模式仍是硬预算（`event.next → -1`、`present` 在已有帧后超时返回 `-8`）；长期人工真窗请 `--timeout-ms 0`。
- **`event.poll`**：保留旧语义（不投递输入）；交互模式下仅额外响应关窗/退出/脚本/预算并泵窗口。新 guest 用 `event.next`。
- **`--window` 在非 macOS**：`hn_window_stub.c` → `window.open` 返回 `-1`，guest 退化为 headless `--events` 循环（无真窗）；`--window`
  不会在 stub 构建上自动报错（由 guest 处理 `-1`）。
- **环境**：本机验证会话为锁屏/仅壁纸桌面（见上「验证记录」）；OS 级 hover/点击/键盘/关闭按钮的人工验收需解锁桌面执行；合成事件
  `--events`、in-process `cocoa_probe`、WindowServer `CGWindowList` 证据不依赖解锁。

## M2：`hn:os/text` ABI v0.3 与 sidecar CSS（2026-12-18）

- **新增 import**：`hn:os/text {available, shape, raster_glyph}`（契约见 `engine/README.md` "`hn:os` ABI v0.3"）与 `hn:os/app sidecar_css`（`--page` 同目录同名 `.css`，对齐 C99 `hncore` 自动装载；缺失/-html → -1，坏缓冲 -4）。
- **实现**：`host/hn_text.h`、`host/hn_text_macos.c`（713 行，纯 C + CoreText/CoreGraphics；字体解析/fallback/bold/italic/advance/cluster/glyph 栅格/字体表去重；`available=1`）、`host/hn_text_stub.c`（`available=0`）；`host/hn_host.c` 校验 guest 内存后调用；`host/build.sh` 增加 `hn_text_macos.c` + `-framework CoreText -framework CoreFoundation`（C 宿主与 MoonBit 宿主共用；非 macOS 用 stub）。
- **关键口径**：`sans/system → PingFang SC`（先 PingFang 再系统 UI，尽量贴近 C99 FreeType 单 face 的拉丁/中文宽度）、`monospace → Menlo`、`serif → Times New Roman`；weight ≥600 → bold trait；italic → italic trait（PingFang 无 italic 时保留 regular）；fallback 由 CoreText CTLine 自动完成；`bearing_y` 上方为正；CGBitmapContext 行 0=顶部（与引擎 y 向下一致）。
- **构建注意**：MoonBit native 宿主通过 `shim.c` `#include` C 侧文件；MoonBit 只跟踪 `shim.c`，`host/build.sh` 已自动 `touch moonbit/shim.c` 防止缓存旧 host（M2 曾出现 C/MB 文本不一致，修后 PNG 逐字节一致）。
- **验证**：C host / MoonBit host 对 engine（showcase 640×360、inline-flow 等）PNG 逐字节一致；`spikes/window/run_e2e.sh` 146/146、`spikes/phase0/run_e2e.sh` 114/114；文本/CJK/粗斜体/等宽/混排由 `spikes/parity` 10 例与 text-host 探针覆盖（path 在 `docs/phase1-text-layout.md` §1；探针源未入库）。`spikes/text/` 未单独建 harness（文本服务经真实 engine + parity 验证）。
- **已知限制**：无 BiDi/竖排/复杂脚本；weight 300 不变细；PingFang italic 缺失；字体表最多 4096；文本缓冲 ≤1MiB/family ≤4KiB/size ≤1024px；sidecar CSS 仅同名一份（不解析 `<link>` 在 host 侧；`<link>` 由引擎读取）。


## M3：`hn:os/system` + `hn:os/net`（2026-12-18）

- **新增 import**：`hn:os/system request`（`sys://` 路由 → HTML 片段；`store` 持久化 `~/.html-native/store/default.json`（JSON 转义）、`clipboard`、`notify` 受控简化、`open` no-op/受控）、`hn:os/net {connect,read,write,close}`（fd 表 1..16；阻塞 connect 5s / read-write 10s 超时；`--allow-host h1,h2` 或 `HN_ALLOW_HOST`，`*` 全放行、空拒绝；`localhost/127.0.0.1` 不自动放行）。
- **注册**：`host/hn_host.c` 末尾 `hn_os` import 表含上述 6 项；guest 指针/长度校验；cleanup 关闭 fd。`host/build.sh` 无新增 framework（POSIX socket/poll）。
- **验证**：`engine/net` 8 + `engine/hx` 6 native 测试；`spikes/hx/run_e2e.sh` **24/24**（sys:// hx + 本地 HTTP 18080 allow/deny/manifest）；M1/M2 e2e 146/146 + 114/114；`spikes/parity` 无回归。`spikes/net/run_e2e.sh` **252/252**（C/MB host 各 126：sys 路由/非法参数/allowlist/HTTP/部分读写/fd 上限/DNS 等）。
- **sys:// host 策略**：host 基策略 `--sys-policy <list>` / `HN_SYS_POLICY`（`*` 全允许默认、`deny`/`none` 全拒、逗号路由前缀白名单）；**guest `set_policy` 只能收窄（交集），不能放宽**；`--sys-policy-locked` 忽略 guest `set_policy`，仅用 host 基策略；`--sys-policy-token T` 要求 guest manifest `hn-system-token` 匹配，否则拒绝并回退基策略；host 在未收到策略前默认 deny all；`system.request` 拒绝返回 -1 + 日志 `denied by host policy`；引擎按 manifest `hn-system` 同步（未声明→`*` 兼容 C99）；`spikes/net` guest 显式 `set_policy("*")`。`spikes/hx` 验证 `--sys-policy host` 与 `--sys-policy-locked` 下 host 允许/uptime 被拒；manifest `hn-kv`/`hn-clipboard`/`hn-notify` 独立 deny 开关（37/37）。
- **daemon 安全**：`spikes/daemon/daemon.py` socket chmod 0600；`--same-uid`/`--peer-uid` peer 凭据校验；`--token` 共享密钥；详见 `spikes/daemon/README.md`。
- **keep-alive**：引擎 `http_pool` 复用 HTTP/1.1 keep-alive 连接（host net fd 复用）；server 关闭/无长度帧时自动关闭。
- **TLS**：OpenSSL@3（Homebrew；`host/build.sh` 检测并定义 `HN_HAVE_TLS`；无 OpenSSL 时 `tls_connect` 返回失败）。
- **内置默认字体**：`app.asset("@default-400"|"@default-700")` → `assets/fonts/NotoSansSC-{Regular,Bold}.ttf`（`HN_ASSET_ROOT` 可覆盖根目录；Noto Sans SC 子集，SIL OFL）。
- **额外 CSS**：`--extra-css <file>` 在 sidecar `<page>.css` 之后追加（daemon `--css` 对 path app 使用）。
- **`--daemon` 子集**：stdin JSON-lines（`ping`/`event`（坐标或 `target` id）/`shot`/`text`/`dom`/`stats`/`close`；`stats` 返回 sys_requests/sys_denied/net_requests/net_denied/policy 审计计数；`dump` 返回近似绘制操作计数（cmds）；`applets` 返回空列表；`eval` 支持表达式子集 + `document.title`/`document.body.textContent`/`document.getElementById("id").textContent`（无 JS 运行时）；`text` 读 `hn:os/app publish_text` 快照、`dom` 读 `publish_dom` 轮廓；headless 单页 `--page`；响应 stdout，日志 stderr）；`spikes/daemon/run_e2e.py` 11/11。完整 C99 多应用 daemon/Unix socket/CLI 未做。
- **已知**：同步阻塞；`https`/TLS、keep-alive、gzip、IPv6 未做；store 已落盘（非原子写/无锁）；完整 daemon/CLI 协议与 manifest 全量权限未做（见 `docs/phase1-network-agent.md` §5）；`sys://` 默认允许（对齐 C99 示例）。


## M4 平台 stub 路径（2026-12-19）

- `HN_FORCE_STUB=1 host/build.sh --no-mb`：Darwin 上也强制 `hn_window_stub.c` + `hn_text_stub.c`，不链接 Cocoa/CoreText，跳过 MoonBit native host；用于验证非 macOS 可移植路径能编译并 headless 渲染（`examples/inline-flow.html` 700×340，位图文本回退，rc=0）。详见 `docs/phase2-platforms.md`。
- Linux/Windows 真窗口/文本后端未实现；stub 仅 headless。


## 文本 fast path（M4 性能）

- `hn_text_macos.c`：`text_len <= 12` 且全为可打印 ASCII、`CTFontGetGlyphsForCharacters` 全部有字形时，走 `CTFontGetAdvancesForGlyphs` 直出（无 CTLine/attributed-string、无 kerning）；缺字形回退完整 CTLine。冷启动 2000 卡首帧 372→348ms；对等/回归无变化（见 `docs/phase2-performance.md`）。


## 平台抽象层边界（2026-12-28 收口）

通用宿主 `hn_host.c` 与具体操作系统之间只通过三个接口头文件交互，`hn_host.c` 内不再出现 macOS 专属系统命令/API（`pbcopy`/`pmset`/`osascript`/`/usr/bin/open`/`sysctlbyname` 等全部下沉）：

| 抽象接口 | 接口头 | macOS 实现 | 可移植回退 |
|---|---|---|---|
| 窗口与输入事件 | `hn_window.h` | `hn_window_macos.c`（Cocoa/AppKit） | `hn_window_stub.c` |
| 文本整形/光栅回退 | `hn_text.h` | `hn_text_macos.c`（CoreText） | `hn_text_stub.c` |
| 平台 OS 服务（内存/电量/剪贴板/打开链接/通知） | `hn_platform_os.h` | `hn_platform_os_macos.c` | `hn_platform_os_stub.c` |

移植到新平台只需按接口头实现对应文件并在 `build.sh` 里选用，无需改动 `hn_host.c` 与引擎 `hn:os` ABI；`HN_FORCE_STUB=1` 可构建纯可移植 stub 宿主做回归（`spikes/platform/run_stub.sh`）。
