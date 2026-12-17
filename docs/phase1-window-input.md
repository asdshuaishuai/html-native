# M1 报告：真窗 + 输入事件 + 交互式伪 3D

> 分支：`feat/moonbit-wasm-engine` · 日期：2026-12-17 · 计划：`docs/phase1-window-input.md` 对应的 M1（见 `exit_plan_mode` 批准稿；本文件为执行记录）。
> 代码：`engine/cmd/engine/{main,runtime,event,paint,hn_os}.mbt`、`engine/layout/hit.mbt`、`engine/render/canvas.mbt`、`host/hn_host.c`、`host/hn_window*.c`、`demos/pseudo3d/*`、`spikes/window/`。
> 结果：**M1 功能完成，host e2e 146/146、Phase 0 回归 114/114、引擎 native 测试 57/57；真窗 + 合成事件 + 交互式伪 3D 跑通。** 性能未完全达到规划里的 hover ≤25 ms（见 §5，如实记录）；OS 级真实鼠标/键盘因本机锁屏需解锁桌面人工验收（§6）。

## 1. 交付内容

1. **`hn:os` ABI v0.2（additive，旧 `event.poll` 保留）**：`app.interactive`、`window.{open,set_title,set_click_through,cursor,close}`、`event.next(out_ptr,out_cap,timeout_ms)`；32 B 头 + UTF-8 文本事件包；窗口 flags（frameless/transparent/click-through/always-on-top/no-shadow/draggable）；完整契约见 `engine/README.md` 的 "`hn:os` ABI v0.2"。
2. **macOS 真窗壳（host）**：`host/hn_window_macos.c`（纯 C + Objective-C runtime；Cocoa/NSWindow/NSView、RGBA→预乘 BGRA→CGImage、鼠标/键盘/滚轮/焦点/关窗/拖拽、`nextEventMatchingMask + sendEvent` 手动泵）+ `hn_window_stub.c`；C host 与 MoonBit native host 都链接窗口后端；`host/build.sh`、`host/moonbit/{shim.c,moon.pkg}` 同步。
3. **CLI**：`--window`（真窗）、`--events <file>`（合成事件脚本，headless 或与窗口合并）、`--out`（交互模式也写最后帧）、`--frames`（交互默认不限；显式 N 时第 N 帧后退出）、`--timeout-ms`（仍为硬预算；人工真窗可 `0`）。脚本格式：`move/down/up/scroll/key/wait/close` + `#` 注释。
4. **引擎事件循环**：`app.interactive()!=0` 时进循环；初始 paint/present；`--events` 或真窗事件 → 命中测试 → `hovered/active/focused` → 重新级联/布局/绘制/present；空闲 `event.next` 250 ms 阻塞、动画 16 ms；退出（`event.next` 返回 -1）前若 dirty 会补绘最后一帧；`window.close()` 后收口。
5. **命中测试**：`engine/layout/hit.mbt`（纯逻辑，3 个 native 测试）：后绘制优先（子元素逆 DOM 序）、`overflow:hidden|clip` 裁剪、body 视口兜底、视口外 -1、文本命中父元素；不含 z-index/3D 投影/`pointer-events`（M2/M4）。
6. **伪类与交互**：`StyleEnv.with_hover/with_active/with_focus` 驱动 `:hover/:active/:focus`；`showcase.html` 加 `.tilt-stage:hover .tilt-card` 规则（左/右卡 hover 角度切换）；`cursor` 映射（pointer/text/default）→ `window.cursor`。
7. **声明式 3D 动画**（无 JS）：`<hn-scene hn-spin="18">`（绕 Y deg/s）、`<hn-scene hn-spin-x>`、`<hn-mesh hn-spin>`、`<hn-mesh hn-wave-speed="1.2">`（rad/s 推进波相位）；`hn-bench` 帧用 `t=i*16 ms`，窗口用 `now_ms()-start`；`demos/pseudo3d/interactive.html` 为 showcase + hover + cube spin + mesh wave。
8. **静态组件离屏缓存**：`hn-mesh`/`hn-scene`/`tilt-card` 命中缓存直接 1:1 合成（`blit_image_1to1`，0/255 像素快路径）；缓存 key = 类型 + box + 图片/参数 + 旋转/相位；`hn-bench` 与带动画属性组件禁用；上限 16 项；当前单文档无需失效。`--events`/窗口默认启用；headless one-shot 不启用（避免缓存合成带来的 ≤1 灰阶舍入差异）。
9. **渲染优化（为交互帧）**：`Canvas::fill_round_rect` 不透明行段快路径（2D 稳态 35→11 ms）；`Canvas::blit_image_copy` 全帧单次连续拷贝（背景缓存）；`blit_image_1to1`；背景渐变缓存（M0 已有）。
10. **演示/文档/夹具**：`demos/pseudo3d/{showcase.html,interactive.html,bench.html,hover.events}`；`screenshots/{showcase,bench,interactive}.png`；`spikes/window/`（事件 guest、脚本、cocoa_probe、verify_e2e、run_e2e、README）；host/engine README 更新。

## 2. 引擎循环（数据流）

```
_start:
  page → parse → manifest → [interactive] window.open(manifest title/w/h/flags/x/y)
  → 初始 compute_styles/ layout / paint(anim=0, cache=on) → present
  loop:
    if dirty || animated:
      styles = compute_document_styles(env.with_hover(hovered).with_active(active).with_focus(focused))
      layout = layout_document(...)
      paint(anim_ms = now-start, cache=on) → present
      cursor = cursor_kind_of(styles, hovered) → window.cursor (变化时)
    timeout = animated ? 16 : 250
    rc = event.next(buf, 512, timeout)
    while rc > 0:
      decode_event → move: hit_test → hovered
                   → down: hovered/active/focus(=可聚焦元素)
                   → up: active=-1
                   → scroll/key/text: 记录/忽略（M1 不消费）
      rc = event.next(buf, 512, 0)
    if rc < 0: quit_requested = true（下一轮先补绘 dirty 再退出）
  window.close() → exit
```

headless（`interactive()==0`）：one-shot 或 `hn-bench`（`t=i*16ms`、cache off）；语义与 Phase 0 相同。注意：**M0 提交的 `showcase.png` 背景实际是平色**（当时背景缓存 `blit_image_copy` 方向写反，渐变缓存图被画布覆盖，已在本轮修复）；M1 one-shot 重新正确画出 `.page` 渐变，截图已更新；与 M0 的差异 = 背景渐变 + 圆角反锯齿近似（少量边缘像素，最大 ~37/255）；交互（cache on）与 one-shot（cache off）差异 ≤1 灰阶。

## 3. 行为/边界（host 侧已由 `spikes/window` 覆盖）

- 事件包：`kind/x/y/dx/dy/key/mods/text_len + text`；鼠标坐标内容区 CSS px（左上原点、y 向下）；按钮 0=左/1=中/2=右；`key` 用 `hnp_key`；`mods` 用 `HN_MOD_*`；滚动 dy 正=下；key-down 带可打印文本（Ctrl/Cmd 不带）。
- 窗口：单窗；固定内容尺寸；`flags 0x1 frameless`（style=0；否则 Titled|Closable|Miniaturizable）、`0x2 transparent`（alpha 保留）、`0x4 click-through`、`0x8 always-on-top`、`0x10 no-shadow`、`0x20 draggable`（view 内手动拖窗）；`x/y=-32768` 居中；`window.open` 回写实际内容尺寸 → `app.width/height` 与 present 校验。
- 关窗：关闭按钮/Esc/⌘W/⌘Q → 队列排空后 `event.next` 返回 -1；guest `window.close()` → 立即关窗 + `exit_requested`；guest 退出/trap 后 host 兜底关窗。`--events` 脚本末尾隐含 EXIT（尾部 wait 等到点）；`--frames N` 交互下第 N 帧后下一 `next` 返回 -1；`--timeout-ms` 默认 15000（人工真窗传 0）。
- 已知限制：retina 上 1x 内容帧由 CG 放大（无 HiDPI 原生渲染）；无 resize/scale/IME/text 事件（kind 7 预留）；`hn-draggable=true` 默认（元素拖拽页面前需设 `hn-draggable=false`）；无多窗口；`--window` 在非 macOS stub 上 `open=-1`（退化 headless 循环）。

## 4. 验证（2026-12-17，当前工作树）

| 验证 | 结果 |
|---|---|
| 引擎 native 测试 `cd engine && moon test --target native` | **57 passed / 0 failed**（原 54 + hit_test 3） |
| M1 host e2e `spikes/window/run_e2e.sh`（含构建） | **146 passed / 0 failed / 0 skipped**；含 `cocoa_probe` **61/61**（真实 NSApp 泵 + 合成 NSEvent：鼠标/键盘/滚轮/焦点/Esc/⌘W/performClose/拖拽/透明 alpha/像素方向） |
| Phase 0 回归 `spikes/phase0/run_e2e.sh --no-build` | **114 passed / 0 failed**（旧 guest A–K 全绿；L 段已把 4 项占位日志断言更新为新 engine 日志/资产 trace；MoonBit host 与 C host PNG 逐字节一致） |
| 真实 engine hover（showcase, 1280×880） | headless `--events`：帧 fnv 变化（hover 重绘），移出恢复；`--window --events`：窗口 `flags=0x21 style=0 visible=1`、帧上屏、关闭 exit 0；**窗口 `--out` PNG 与 headless 逐字节相同** |
| 真实 engine 动画（interactive.html） | `--window --events`（wait 700ms/close）：16 帧、open/closed、exit 0；headless `wait 1000`：21 帧 |
| MoonBit native host | `hn-host-mb` headless + `--window --events` 通过；hover PNG 与 C host/headless 逐字节一致 |
| 从零构建 | `rm -rf host/build host/moonbit/_build && host/build.sh` → C host 22,654,504 B + MB host 22,751,784 B；`run_e2e.sh` 可重建 guest/probe |
| 锁屏环境 | 本机桌面锁屏/仅壁纸：窗口可创建（WindowServer onscreen=1）、drawRect/快照正常、手动泵 + `postEvent/sendEvent` 事件可达；但 `NSApp isActive=0/isKeyWindow=0`、`CGEventPost` 不投递、`screencapture` 只拍壁纸 → OS 级真实键鼠需解锁桌面人工验收（步骤见 `host/README.md`） |

## 5. 性能实测（Apple M4 / macOS arm64；wasmtime 48.0.2；1280×880；release）

| 场景 | 结果 |
|---|---:|
| showcase 静态 one-shot paint（含 3 份 PPM 解码 ~2.5 MB） | **92–93 ms**；host 总 ≈205 ms（compile ~32–48 ms、PNG ~57 ms） |
| hover-only（showcase `--events`，单卡切换）稳态 paint | **~33–34 ms/帧**（≈30 fps）；左→右直接切换时两张卡各 miss 一次：**~44.5 ms/帧** |
| 动画交互页（interactive，1 s `--events`）稳态 paint | **30.3–31.8 ms/帧**（≈31–33 fps；2 卡命中缓存 + mesh/cube 每帧重绘） |
| bench（`hn-bench=120`，动画、cache off） | **31.0–32.3 ms/帧**；首帧 paint 65–67 ms（含资产） |
| 2D-only 稳态（背景缓存 + 4 圆角面板 + 文本） | 优化前 35 ms → 圆角行段快路径后 **~11 ms**（背景 ~7 ms，2D 内容 ~4 ms） |
| 组件缓存统计（hover 单卡切换 4 帧示例） | cache_hits 9 / misses 7（初始 4 + 3 次 hover 重绘）；动画页 1 s：hits 40 / misses 2 / bypass 42 |
| RSS | headless ≈70–75 MB；真窗 ≈123–125 MB；`hn-host` 22.65 MB、`hn-host-mb` 22.75 MB；engine wasm ≈396.8 KB |
| 缓存 PNG vs one-shot | 交互（cache on）与 one-shot（cache off）差 ≤1 灰阶（1:1 合成/抗锯齿舍入）；`--window` 与 headless 交互逐字节一致 |

**与规划目标对照（如实）**：规划写 hover ≤25 ms、动画 ≤35 ms。动画达成（30–32 ms）；**hover 未达 25 ms**（单卡切换 33–34 ms、直接切换 44.5 ms）：hover 帧需重渲染被悬停卡（含阴影/光泽/2 层）+ 3 个缓存组件 1:1 合成 + 整页背景/2D；渲染器热路径优化（SIMD、静态层整页缓存、减少阴影/层数、render_scale 复用）留 M4，M4 硬目标 1280×880 60 fps。M1 的交互仍可用（≈22–30 fps，取决于切换模式）；实测波动受本机负载影响（同一命令曾 33→45 ms），表中给多轮范围。

## 6. 人工验收步骤（需解锁桌面/正常 Aqua 会话）

```bash
host/build.sh
# 真窗交互（不传 --events；关闭硬预算；Esc/⌘W/关闭按钮退出）
./host/build/hn-host --window --page demos/pseudo3d/interactive.html --timeout-ms 0
```
1. 窗口出现（默认无边框 1280×880，标题 Neb / Pseudo 3D Interactive）；cube 旋转、mesh 波浪。
2. 鼠标移到左卡：卡片更正面（rotateY -20→-9，rotateX 7→3，translateZ 24→34）；移到右卡同理镜像；移出恢复。
3. Esc 或 ⌘W 关闭；进程退出码 0，无残留窗口/进程。
4. 可选：`--window --page showcase.html --timeout-ms 0` 验证 hover-only；`--window --out /tmp/x.png` 关闭后落最后一帧；`--events demos/pseudo3d/hover.events` 无 GUI 的合成事件回归。
5. 说明：默认 `hn-draggable=true`，在卡片/空白处按住拖动会移动窗口；要验证元素拖拽交互需页面设 `<meta name="hn-draggable" content="0">`。

## 7. 已知缺口 / 下一步

- OS 级真实鼠标/键盘（本机锁屏，仅 in-process 探针 + 合成脚本覆盖）；真实桌面人工验收待解锁环境。
- 无 resize/HiDPI 原生渲染/多窗口；无 IME/text 事件/表单编辑（M2）；无 CSS transition/keyframes（hover 为硬切换；M4 采样）。
- CSS 3D 仍只识别 "perspective 容器 + `.tilt-card` + 子 `<img>`"（不是通用逐元素 3D 合成；M4）；`<hn-scene>` 仍 cube 子集、`<hn-light>` 参数未逐项映射。
- 组件缓存仅单文档；无缓存淘汰策略（到 16 项整体清空）；`cache` 命中率/渲染分项未做细粒度 profile。
- `hn:os/event.next` 文本 kind=7 预留未产出；`event.poll` 旧 ABI 交互分支仅做基本收口。
- 性能：M4 目标见规划（60 fps / SIMD / 静态层 / GPU）；M1 实测见 §5。
- 下一步（M2）：文本接口 + `hn:os/text` 过渡、行内布局/换行、PNG 解码、box-shadow/边框/背景图、8–10 个 C99 静态示例对等；详见后续计划。
