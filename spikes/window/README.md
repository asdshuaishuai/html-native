# spikes/window/ — M1 host ABI v0.2 / 真窗 / 事件 验收

> 分支 `feat/moonbit-wasm-engine` · 2026-12-17 · 所有者：window-host
> 契约：`engine/README.md` 的 "`hn:os` ABI v0.2"；宿主实现：`host/hn_host.c` + `host/hn_window_macos.c`。

本目录是 **host 侧**端到端验收（不依赖真实 engine）：一个小 MoonBit 事件 guest、
合成事件脚本、真窗探针与断言脚本；同时验证旧 Phase 0 guest 不回归。

## 文件

| 路径 | 作用 |
|---|---|
| `cmd/event_guest/main.mbt` | MoonBit wasm 测试 guest：`app.interactive` / `window.open` / `set_title` / `set_click_through` / `cursor` / `close` / `event.next` / `frame.present`；按页配置开窗；事件日志 + 确定性帧（计数器块=事件数、24×24 标记=最后指针事件）。 |
| `pages/event_guest.txt` | guest 页配置（`key=value`，非 HTML）：`title` / `flags` / `x` / `y` / `alpha`。titled 窗（flags=0）。 |
| `pages/event_guest_transparent.txt` | 无边框透明窗：`flags=3`（frameless|transparent），`alpha=1`（背景 alpha=0）。 |
| `scripts/headless.txt` | headless `--events`：move/down/up/scroll/key down a/key up a/key down escape/wait 40/close。 |
| `scripts/timing.txt` | 相对时间：wait 150 / wait 100；断言事件到达间隔。 |
| `scripts/trailing_wait.txt` | 尾部 `wait 120`（无 close）：脚本末尾隐含 EXIT 在 wait 之后才 `-1`。 |
| `scripts/empty.txt` | 空脚本：脚本耗尽 → 首次 `event.next` 即 `-1`。 |
| `scripts/window_smoke.txt` | `--window --events` 真窗脚本化冒烟（指针/滚轮/键/wait 250/close）。 |
| `scripts/window_transparent.txt` | 透明窗冒烟（move/down/up/wait/close）。 |
| `scripts/bad_unknown.txt` / `bad_key.txt` | 非法脚本：exit 2 + `file:line` 报错。 |
| `cocoa_probe.c` | macOS 窗口后端 **in-process** 探针（直接 include `host/hn_window_macos.c`）：窗口 flags/style、RGBA→预乘 CGImage 方向/alpha、经 `NSApp` 泵 + 合成 `NSEvent` 的鼠标/键盘/滚轮/关窗路径；不依赖 OS 辅助功能/解锁桌面。 |
| `verify_e2e.py` | 断言主体（A–H 组，见下）；`HN_HOST=<path>` 可指向临时编译的 host 副本。 |
| `run_e2e.sh` | 构建（host + guest + probe）→ `verify_e2e.py` → 旧 `spikes/phase0/run_e2e.sh --no-build` 回归。 |
| `_build/` `out/` | 构建/输出（gitignore）。 |

## 运行

```bash
# 全量（构建 host + guest + probe；跑窗口 e2e；再跑旧 ABI / phase0 回归）
spikes/window/run_e2e.sh

# 只跑窗口 e2e（复用已构建产物）
spikes/window/run_e2e.sh --no-build --no-phase0

# 单独跑某一步
python3 spikes/window/verify_e2e.py
bash spikes/phase0/run_e2e.sh --no-build
```

依赖同 host：Homebrew `wasmtime` 48.x + `libpng`、`moon`、Apple clang、PIL（`python3 -c 'import PIL'`）。
真窗 smoke 需要 **Aqua 会话 + WindowServer**；SSH/无 GUI 时 verify 明确打印 `skip`（不算失败）。

## 验证矩阵（verify_e2e.py）

| 组 | 内容 |
|---|---|
| A `cocoa_probe` | 61 项（`PROBE RESULT: 61 passed, 0 failed`）：标题栏窗（style=Titled\|Closable\|Miniaturizable，非 Resizable）与无边框透明窗；flags（always-on-top=floating 3 / no-shadow / click-through / draggable）；**WindowServer `CGWindowList` 证据**：titled 窗 onscreen=1 layer=0 frame 320×232（内容 200+标题栏）、无边框置顶窗 onscreen=1 layer=3 bounds 320×200；像素：左上红/右上绿/左下蓝/右下黄/中心红（不翻转）；透明帧 alpha=0 背景保留、128 半透明中心预乘为 (128,0,0,128)；`mouseDown/Up`(100,50)→down/up 0；`mouseMoved`(60,40) / `mouseDragged`(70,45)；right→button 2、other→button 1；scroll wheel down→dy=+16 / up→dy=−16；`keyDown 'a'`→key=26 text="a" mods=0、`keyUp`无文本、shift+'a'→mods=1 text="A"；Return→key=2；Esc→key=1 + close；`performClose:`→delegate windowShouldClose→close 且窗仍可见（延迟到 host 收口）；Cmd+W→close；draggable 下 down/move/up 均送达；NSView 快照落盘到 `out/cocoa-probe-opaque.png` / `out/cocoa-probe-alpha.png`（真实 Cocoa 绘制结果）。 |
| B 旧 one-shot | 无 `--window/--events`：`interactive=0`、不调 `window.open`、1 帧、`--bench` 仍 `host=headless`、PNG 像素正确。 |
| C headless `--events` | events 顺序/内容（move/down/up/scroll/key down a/key up a/key down escape）；`window.open -> -1`；close→`event.next -1`；frames=8（默认不限）；`--out` 写末帧且计数器块=7、标记=scroll 青色@ (120,90)；`--verbose` 有 `event.next -> kind=`。 |
| D `--frames 3` | 交互模式显式 `--frames`：present 3 帧后下一次 `event.next` 直接 −1；只收到 move/down 两个事件；末帧块=2、标记=down 红@ (100,80)。 |
| E 相对时间 | `wait 150`/`wait 100`：事件到达间隔 ≥110/≥70 ms；close 后 `-1`；wall ≥230 ms；frames=4。 |
| F 耗尽/尾 wait | 尾部 `wait 120` 在 120 ms 后才隐式退出；空脚本首次 next 即 −1、仅 1 帧。 |
| G CLI 错误 | 未知命令/未知键名/missing file/`--frames 0` → exit 2，报错含 `file:line`。 |
| H 真窗 smoke | titled 480×320：`[hn_window] open ... style=7 visible=1`、`window.open rc=0 viewport=480x320`、脚本事件按序送达、wait 250 后 close→−1、窗口 `[hn_window] closed`、`--out` 480×320 PNG、bench `host=window`；透明 320×200：`flags=0x03 style=0`、PNG 同时含 alpha=0 背景与 alpha=255 前景；`--window` 无 events + `--timeout-ms 400`：预算到 → next −1、窗关闭、初始帧落盘。 |

## 关键行为约定（实现细节）

- **交互模式** = `--window` 或 `--events`（`app.interactive()==1`）；否则 one-shot/bench（旧语义）。
- `window.open`：headless（仅 `--events`）返回 `-1`；`--window` 成功返回 0，并把窗口**实际内容尺寸**写回 `app.width/height` 与 present 校验。单窗：重复 open → `-2`。
- **`--events` 时间线**：从第一次 `event.next`/`poll` 调用起算；`wait ms` 累加；到期事件注入 host 队列（上限 256）；脚本末尾隐含 EXIT（尾部 `wait` 等到点才 −1）；`close`=EXIT；EXIT 到达且队列已空 → −1；队列非空先出队。`--window --events`：脚本到期事件先入队、再泵真实事件（已入队的真实事件按 FIFO 先出）。
- **`event.next`** 返回：`>0` 字节数；`0` 超时；`-1` 关窗/脚本结束/`--frames` 达到/`--timeout-ms` 预算；`-2` 缓冲非法（`out_cap<32` 或越界）。`text_len` 超 `out_cap-32` 截断并回写实际长度。
- **关窗路径**：关闭按钮 → delegate `windowShouldClose:` 返回 NO + `close_requested`（队列排空后 next −1）；Esc / ⌘W / ⌘Q → 先入队 key-down 再 `close_requested`；guest `window.close()` → 立即关窗 + `exit_requested`；guest 退出后 host 兜底 `hn_window_close()`。`--out` 在 `_start` 返回后写最后帧。
- **窗口后端**：`hn_window_macos.c`（纯 C + ObjC runtime，`objc_msgSend`/`class_addMethod`，链接 Cocoa/QuartzCore/CoreGraphics；不调用 `[NSApp run]`，`hn_window_pump` 用 `nextEventMatchingMask:untilDate:inMode:dequeue:` + `sendEvent:`）。输入在 view 回调捕获（`mouseMoved/mouseDragged/mouseDown/rightMouseDown/otherMouseDown/.../scrollWheel/keyDown/keyUp/flagsChanged`），拖拽在 view 内用 `mouseDown/mouseDragged/mouseUp` 手动手动实现（`mouseDownCanMoveWindow=NO`，避免 AppKit 后台拖拽吞掉 mouseUp）。透明窗：`opaque=NO` + clear 背景 + RGBA→BGRA 预乘 `kCGImageAlphaPremultipliedFirst|32Little` 的 CGImage；unflipped NSView 中 `CGContextDrawImage` 不翻转即正确。滚轮：Cocoa `scrollingDelta` 正=向上 → ABI 取负（dy 正=下、dx 正=右）；非精确滚轮 ×16 转像素。
- **已知边界**：单窗；内容尺寸固定（无 Resize）；1x 内容帧由 CoreGraphics 缩放到 Retina backing（无 HiDPI 渲染）；`flagsChanged` 只更新状态不产生独立事件（ABI 无 modifier-only kind）；`text` kind=7 在 M1 host 不产出（printable 文本随 key-down 的 text 字段）；拖拽移动窗口时鼠标坐标相对窗口近似不动；`draggable=1`（engine manifest 默认）时内容拖拽会移动窗口（需要元素拖拽的页面应设 `hn-draggable=false`）。

## 实测结果（2026-12-17）

- `spikes/window/run_e2e.sh --no-build --no-phase0`：**146 passed, 0 failed, 0 skipped**。
- `spikes/phase0/run_e2e.sh --no-build`：**114 passed, 0 failed, 0 skipped**（旧 guest A–K 全绿；L 段 4 项占位日志断言已更新为新 engine 日志/资产 trace）。
- 真实 engine：`showcase.html` + `move 343 311 / wait 100 / close`（1280×880）headless 与 `--window` 均 exit 0、2 帧、hover 重绘（fnv 变化），真窗 `flags=0x21 style=0 visible=1`，两版 `--out` PNG 逐字节相同。
- MoonBit native host（`hn-host-mb`）headless `--events` 与 `--window --events` 均通过。
- 详见 `host/README.md`「M1 验证记录」。

## 环境限制（本机实测）

本机有 Aqua/WindowServer，但桌面处于**锁屏/仅壁纸**状态：窗口可创建（`visible=1`）、`drawRect`/快照正常、`NSApp` 泵 + `postEvent:`/`sendEvent:` 事件送达 view 正常；但 `NSApp isActive=0`、`isKeyWindow=0`（`activateIgnoringOtherApps:`/`[NSApp activate]`/System Events 均无法激活），`CGEventPost` 不投递，`screencapture` 仅拍到空桌面。
因此：**像素/输入/关闭路径**由 `cocoa_probe`（in-process，经真实 NSApp 泵）+ `--window --events` 脚本化冒烟覆盖；**OS 级 hover/真实键盘（Esc/⌘W/关闭按钮）** 需在解锁的正常桌面人工验收（步骤见 `host/README.md`）。
