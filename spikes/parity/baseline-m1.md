# M1 基线快照 — C99 静态对等（spikes/parity）

> **历史快照**：2026-12-18 02:09 CST，M2 实现前（M1 引擎）的首次完整对等运行；`REPORT.md` 会在 M2 完成后重跑覆盖，本文件保留作对照。
> **采集说明**：采集时（02:07–02:09）lead 的 M2 进行中构建已把 `engine/_build/wasm/release/build/cmd/engine/engine.wasm` 换成导入 `hn:os/app::sidecar_css` 的新版，而 `host/build/hn-host` 仍是 M1 版（23:37），ABI 不匹配导致默认运行 10 例全部 instantiate 失败（`unknown import: hn:os/app::sidecar_css`）。因此本基线使用 **M1 host（sha256 `979b38b1…`）+ 从 `c7c1794` HEAD 在 `/tmp` 重建的 M1 engine（sha256 `c82ef502…`，396896 B）** 跑出：
> `git archive HEAD engine | tar -x -C /tmp/hn-m1 && (cd /tmp/hn-m1/engine && moon build --target wasm --release)`。
> 报告里的 `/private/tmp/hn-m1/...` 即该 wasm（不入库）；`host/build/hn-host` 同为 M1 版。下方"报告正文"由 `parity.py` 自动生成（标题保留自动生成原样），"M1 差距解读"为人工分析。

- 生成时间: 2026-12-18 02:09:44 CST
- 分支/提交: `c7c1794`（工作树有 24 项未提交改动）
- 判定口径: 差异像素 = 任一 RGBA 通道差 > **8**；**PASS** ≤ 2.00%，**PARTIAL** ≤ 15.00%，否则 **FAIL**
- 尺寸: 页面 `<meta name="hn-window">` 或 manifest 显式表；`--app-root` 默认 `examples`（manifest 可覆盖为 `.`）
- Oracle: `dist/hncore-macos-arm64`（439 KB, sha256 d43ddef1e685…）
- 新引擎: `host/build/hn-host`（22123 KB, sha256 979b38b15994…）+ `/private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm`（387 KB, sha256 c82ef5028797…）
- Golden: `golden/` 共 10 张 / 724 KB（C99 原尺寸；Pillow 无损重压，逐像素一致；每例渲染两次校验可复现，raw sha256 见 `golden/provenance.tsv`）
- 固定环境: `HN_CLOCK=0`、`HN_RENDER_SCALE=1`（C99 关动画/1x；新引擎仍传入）

## 摘要

- 用例: **10**（core 8 / partial 1 / contrast 1）
- 状态: **PASS** 0 · **PARTIAL** 0 · **FAIL** 9 · **UNSUPPORTED** 1
- core 通过: 0/8（另有 PARTIAL 0）

| 示例 | 类别 | 尺寸 | 状态 | 全页 >8 | 区域 >8 | 最大Δ | 平均Δ | SSIM(全页) | 差异 bbox |
|---|---|---|---|---|---|---|---|---|---|
| inline-flow | core | 700×340 | FAIL | 19.63% | — | 227 | 7.81 | 0.6387 | 20,22–680,338 |
| theme | core | 760×480 | FAIL | 23.86% | — | 237 | 13.42 | 0.7808 | 20,23–760,242 |
| message-card | core | 330×360 | FAIL | 15.22% | — | 235 | 9.60 | 0.7446 | 16,11–313,211 |
| agent-card | core | 360×520 | FAIL | 100.00% | — | 255 | 96.26 | 0.0327 | 0,0–360,520 |
| webpage | core | 520×600 | FAIL | 100.00% | — | 255 | 81.17 | 0.0180 | 0,0–520,600 |
| include-demo | core | 460×560 | FAIL | 23.36% | — | 226 | 5.20 | 0.7460 | 16,16–447,383 |
| ui-kit | core | 920×900 | FAIL | 100.00% | — | 255 | 83.73 | 0.0138 | 0,0–920,900 |
| showcase | core | 920×620 | FAIL | 100.00% | — | 255 | 92.26 | 0.0323 | 0,0–920,620 |
| image-lab | partial | 920×880 | FAIL | 78.34% | 74.43%（PNG+object-fit 段(③④)） | 255 | 56.38 | 0.2493 | 0,0–920,880 |
| inputs | contrast | 460×420 | UNSUPPORTED | 26.51% | — | 229 | 11.38 | 0.7665 | 22,25–438,269 |

## 依赖与已知不支持项

| 示例 | 类别 | 依赖标签 | 已知差异 / 不支持项 |
|---|---|---|---|
| inline-flow | core | inline-css | 纯文本用例，不依赖外部 CSS/图片；M2 文本+行内布局核心用例（尺寸取自 screenshots/inline-flow.png 1400x680 @2x） |
| theme | core | inline-css, css-vars, gradient | 初始态 760x480 不触发窄屏分支；transition 不参与静态态 |
| message-card | core | inline-css, gradient, hx-ignored | hx-get/sys:// 属性初始态不执行（#live 为空）；:hover 不参与静态态 |
| agent-card | core | css:same-name, button, hx-ignored | 页面无 <link>，C99 靠同名 .css 自动装载；新引擎需同口径（或由 host 提供文档路径）；<button> UA 样式需对齐；hx-get 不执行 |
| webpage | core | css:link, opacity, hx-ignored | 依赖 <link> 外链 CSS；hx-get="sys://uptime" 初始态保持占位 …；表格为 div.row 模拟 |
| include-demo | core | include, inline-css, gradient | include 相对路径须按文档/片段目录解析（engine/html 已有）；本页实际无图片（PNG 在 image-lab/showcase） |
| ui-kit | core | css:link, shadow, inline-block, pre, gradient | 依赖 <link> 外链 CSS；无同名 ui-kit.css；片段以 .html 后缀提供（内容是纯 CSS）；布局面广（百分比宽高、inline-block、flex） |
| showcase | core | css:same-name, png, shadow, gradient, button, hx-ignored | 同名 CSS 自动装载；src="examples/assets/…" 按仓库根解析（app_root=.，与文档目录不同）；.list 滚动容器初始态在顶端；hx-get 不执行；<button> UA 样式 |
| image-lab | partial | png, gif, lottie, inline-css | M2 明确不含 GIF 动图与 Lottie → 全页 diff 含不支持区；主判定只看 PNG/object-fit 区域（③④ 两段，不含底部说明）；HN_CLOCK=0 时 GIF/Lottie 取第 0 帧 |
| inputs | contrast | form, button, inline-css | 表单控件/IME 不属于 M2（仅作对照）；C99 原生绘制 input 盒、占位文本与 button，预期新引擎不绘制或仅盒背景（尺寸取自 tools/reshoot_docs.c 460x420） |

依赖标签速查：`css:same-name` = C99 `hncore` 按同名 `.css` 自动装载（无需 `<link>`）；`css:link` = `<link rel=stylesheet>` 外链；`include` = `<include src>`；`png`/`gif`/`lottie` = 图片/动画资源；`form` = 表单控件；`hx-ignored` = 初始态不执行的 hx/sys 属性；`shadow`/`opacity`/`gradient`/`css-vars`/`inline-block`/`pre` = 涉及样式/布局面。

## 逐例明细

### inline-flow — FAIL

- 页面: [`examples/inline-flow.html`](../../examples/inline-flow.html)（700×340，尺寸来源: explicit）
- 类别: `core` · 依赖: inline-css
- 特性: 行内 b/i/span/a · CJK 换行 · 基线/行高 1.8 · 行内高亮/圆角 · 纯文本无外部资源
- 已知差异/不支持: 纯文本用例，不依赖外部 CSS/图片；M2 文本+行内布局核心用例（尺寸取自 screenshots/inline-flow.png 1400x680 @2x）
- 结论: **FAIL** — 主指标（全页）差异率 19.63% > 部分阈值 15.00%
- golden 复现: raw `952478` B / sha `14e67059fd47…`；pixel sha `eed6f2d3c7c1…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/inline-flow.html spikes/parity/out/raw/inline-flow.png 700 340`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/inline-flow.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/inline-flow.png --width 700 --height 340 --timeout-ms 15000`
- 全页 diff: 差异像素 **46711** / 238000 = **19.63%**；最大Δ 227；平均Δ 7.81；SSIM 0.6387；bbox 20,22–680,338
- 产物: [`spikes/parity/out/inline-flow.diff.png`](../../spikes/parity/out/inline-flow.diff.png) · [`spikes/parity/out/inline-flow.side.png`](../../spikes/parity/out/inline-flow.side.png) · [`spikes/parity/out/inline-flow.png`](../../spikes/parity/out/inline-flow.png)
- 日志: [`spikes/parity/out/inline-flow.log`](../../spikes/parity/out/inline-flow.log)（新引擎耗时 0.05s）

### theme — FAIL

- 页面: [`examples/theme.html`](../../examples/theme.html)（760×480，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: inline-css, css-vars, gradient
- 特性: CSS 变量 · flex 双栏 · 渐变按钮 · 边框/圆角 · 中文 · @media(max-width:600px)
- 已知差异/不支持: 初始态 760x480 不触发窄屏分支；transition 不参与静态态
- 结论: **FAIL** — 主指标（全页）差异率 23.86% > 部分阈值 15.00%
- golden 复现: raw `1459858` B / sha `cb6db68382d8…`；pixel sha `be16b9fc60f8…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/theme.html spikes/parity/out/raw/theme.png 760 480`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/theme.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/theme.png --width 760 --height 480 --timeout-ms 15000`
- 全页 diff: 差异像素 **87043** / 364800 = **23.86%**；最大Δ 237；平均Δ 13.42；SSIM 0.7808；bbox 20,23–760,242
- 产物: [`spikes/parity/out/theme.diff.png`](../../spikes/parity/out/theme.diff.png) · [`spikes/parity/out/theme.side.png`](../../spikes/parity/out/theme.side.png) · [`spikes/parity/out/theme.png`](../../spikes/parity/out/theme.png)
- 日志: [`spikes/parity/out/theme.log`](../../spikes/parity/out/theme.log)（新引擎耗时 0.05s）

### message-card — FAIL

- 页面: [`examples/message-card.html`](../../examples/message-card.html)（330×360，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: inline-css, gradient, hx-ignored
- 特性: 中文 · 行内 b/span · 渐变头像 · flex 按钮 · 圆角/边框 · margin-top:auto 底部锚定
- 已知差异/不支持: hx-get/sys:// 属性初始态不执行（#live 为空）；:hover 不参与静态态
- 结论: **FAIL** — 主指标（全页）差异率 15.22% > 部分阈值 15.00%
- golden 复现: raw `475663` B / sha `5f125b427d5b…`；pixel sha `778647428e1f…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/message-card.html spikes/parity/out/raw/message-card.png 330 360`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/message-card.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/message-card.png --width 330 --height 360 --timeout-ms 15000`
- 全页 diff: 差异像素 **18076** / 118800 = **15.22%**；最大Δ 235；平均Δ 9.60；SSIM 0.7446；bbox 16,11–313,211
- 产物: [`spikes/parity/out/message-card.diff.png`](../../spikes/parity/out/message-card.diff.png) · [`spikes/parity/out/message-card.side.png`](../../spikes/parity/out/message-card.side.png) · [`spikes/parity/out/message-card.png`](../../spikes/parity/out/message-card.png)
- 日志: [`spikes/parity/out/message-card.log`](../../spikes/parity/out/message-card.log)（新引擎耗时 0.04s）

### agent-card — FAIL

- 页面: [`examples/agent-card.html`](../../examples/agent-card.html)（360×520，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:same-name, button, hx-ignored
- 特性: 同名 agent-card.css（C99 自动同载）· flex · 边框/圆角 · 中文 · 真实 <button>
- 已知差异/不支持: 页面无 <link>，C99 靠同名 .css 自动装载；新引擎需同口径（或由 host 提供文档路径）；<button> UA 样式需对齐；hx-get 不执行
- 结论: **FAIL** — 主指标（全页）差异率 100.00% > 部分阈值 15.00%
- golden 复现: raw `749443` B / sha `bb3b2fe7d409…`；pixel sha `40dd88a6030c…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/agent-card.html spikes/parity/out/raw/agent-card.png 360 520`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/agent-card.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/agent-card.png --width 360 --height 520 --timeout-ms 15000`
- 全页 diff: 差异像素 **187200** / 187200 = **100.00%**；最大Δ 255；平均Δ 96.26；SSIM 0.0327；bbox 0,0–360,520
- 产物: [`spikes/parity/out/agent-card.diff.png`](../../spikes/parity/out/agent-card.diff.png) · [`spikes/parity/out/agent-card.side.png`](../../spikes/parity/out/agent-card.side.png) · [`spikes/parity/out/agent-card.png`](../../spikes/parity/out/agent-card.png)
- 日志: [`spikes/parity/out/agent-card.log`](../../spikes/parity/out/agent-card.log)（新引擎耗时 0.04s）

### webpage — FAIL

- 页面: [`examples/webpage.html`](../../examples/webpage.html)（520×600，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:link, opacity, hx-ignored
- 特性: 外链 webpage.css · 语义标签(header/nav/ol/ul/blockquote/footer) · inline-flex · hsl/hex3/rgba/rem/vw · 相邻兄弟 opacity · 中文
- 已知差异/不支持: 依赖 <link> 外链 CSS；hx-get="sys://uptime" 初始态保持占位 …；表格为 div.row 模拟
- 结论: **FAIL** — 主指标（全页）差异率 100.00% > 部分阈值 15.00%
- golden 复现: raw `1248763` B / sha `b4f3c16b5302…`；pixel sha `612ef5cf4796…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/webpage.html spikes/parity/out/raw/webpage.png 520 600`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/webpage.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/webpage.png --width 520 --height 600 --timeout-ms 15000`
- 全页 diff: 差异像素 **312000** / 312000 = **100.00%**；最大Δ 255；平均Δ 81.17；SSIM 0.0180；bbox 0,0–520,600
- 产物: [`spikes/parity/out/webpage.diff.png`](../../spikes/parity/out/webpage.diff.png) · [`spikes/parity/out/webpage.side.png`](../../spikes/parity/out/webpage.side.png) · [`spikes/parity/out/webpage.png`](../../spikes/parity/out/webpage.png)
- 日志: [`spikes/parity/out/webpage.log`](../../spikes/parity/out/webpage.log)（新引擎耗时 0.05s）

### include-demo — FAIL

- 页面: [`examples/include-demo.html`](../../examples/include-demo.html)（460×560，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: include, inline-css, gradient
- 特性: 3 条 <include> + 2 层嵌套（相对片段目录）· 内联样式 · 渐变/边框/圆角 · 中文
- 已知差异/不支持: include 相对路径须按文档/片段目录解析（engine/html 已有）；本页实际无图片（PNG 在 image-lab/showcase）
- 结论: **FAIL** — 主指标（全页）差异率 23.36% > 部分阈值 15.00%
- golden 复现: raw `1031103` B / sha `de8c1bfb935e…`；pixel sha `b35b5f82756d…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/include-demo.html spikes/parity/out/raw/include-demo.png 460 560`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/include-demo.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/include-demo.png --width 460 --height 560 --timeout-ms 15000`
- 全页 diff: 差异像素 **60173** / 257600 = **23.36%**；最大Δ 226；平均Δ 5.20；SSIM 0.7460；bbox 16,16–447,383
- 产物: [`spikes/parity/out/include-demo.diff.png`](../../spikes/parity/out/include-demo.diff.png) · [`spikes/parity/out/include-demo.side.png`](../../spikes/parity/out/include-demo.side.png) · [`spikes/parity/out/include-demo.png`](../../spikes/parity/out/include-demo.png)
- 日志: [`spikes/parity/out/include-demo.log`](../../spikes/parity/out/include-demo.log)（新引擎耗时 0.05s）

### ui-kit — FAIL

- 页面: [`examples/ui-kit.html`](../../examples/ui-kit.html)（920×900，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:link, shadow, inline-block, pre, gradient
- 特性: 外链 ui-kit-head.html（纯 CSS 片段）· 复杂 flex/inline-block · 等宽 <pre> · 进度条/柱图 · 边框/渐变 · .kbd box-shadow · 中文
- 已知差异/不支持: 依赖 <link> 外链 CSS；无同名 ui-kit.css；片段以 .html 后缀提供（内容是纯 CSS）；布局面广（百分比宽高、inline-block、flex）
- 结论: **FAIL** — 主指标（全页）差异率 100.00% > 部分阈值 15.00%
- golden 复现: raw `3313218` B / sha `e0cecae19242…`；pixel sha `f4846ca1c676…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/ui-kit.html spikes/parity/out/raw/ui-kit.png 920 900`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/ui-kit.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/ui-kit.png --width 920 --height 900 --timeout-ms 15000`
- 全页 diff: 差异像素 **828000** / 828000 = **100.00%**；最大Δ 255；平均Δ 83.73；SSIM 0.0138；bbox 0,0–920,900
- 产物: [`spikes/parity/out/ui-kit.diff.png`](../../spikes/parity/out/ui-kit.diff.png) · [`spikes/parity/out/ui-kit.side.png`](../../spikes/parity/out/ui-kit.side.png) · [`spikes/parity/out/ui-kit.png`](../../spikes/parity/out/ui-kit.png)
- 日志: [`spikes/parity/out/ui-kit.log`](../../spikes/parity/out/ui-kit.log)（新引擎耗时 0.06s）

### showcase — FAIL

- 页面: [`examples/showcase.html`](../../examples/showcase.html)（920×620，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:same-name, png, shadow, gradient, button, hx-ignored
- 特性: 同名 showcase.css · 4 张 PNG 头像 · 多层 gradient · 4 处 box-shadow · 边框/圆角 · 侧栏/卡片/滚动列表 · 中文 · <button>
- 已知差异/不支持: 同名 CSS 自动装载；src="examples/assets/…" 按仓库根解析（app_root=.，与文档目录不同）；.list 滚动容器初始态在顶端；hx-get 不执行；<button> UA 样式
- 结论: **FAIL** — 主指标（全页）差异率 100.00% > 部分阈值 15.00%
- golden 复现: raw `2282458` B / sha `8c86058876bc…`；pixel sha `83dd45fc73c5…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/showcase.html spikes/parity/out/raw/showcase.png 920 620`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/showcase.html --app-root . --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/showcase.png --width 920 --height 620 --timeout-ms 15000`
- 全页 diff: 差异像素 **570400** / 570400 = **100.00%**；最大Δ 255；平均Δ 92.26；SSIM 0.0323；bbox 0,0–920,620
- 产物: [`spikes/parity/out/showcase.diff.png`](../../spikes/parity/out/showcase.diff.png) · [`spikes/parity/out/showcase.side.png`](../../spikes/parity/out/showcase.side.png) · [`spikes/parity/out/showcase.png`](../../spikes/parity/out/showcase.png)
- 日志: [`spikes/parity/out/showcase.log`](../../spikes/parity/out/showcase.log)（新引擎耗时 0.05s）

### image-lab — FAIL

- 页面: [`examples/image-lab.html`](../../examples/image-lab.html)（920×880，尺寸来源: meta hn-window）
- 类别: `partial` · 依赖: png, gif, lottie, inline-css
- 特性: 8 张 PNG + object-fit(contain/cover/fill/none) · 中文说明；GIF×4、Lottie×2 位于区域外
- 已知差异/不支持: M2 明确不含 GIF 动图与 Lottie → 全页 diff 含不支持区；主判定只看 PNG/object-fit 区域（③④ 两段，不含底部说明）；HN_CLOCK=0 时 GIF/Lottie 取第 0 帧
- 结论: **FAIL** — 主区域「PNG+object-fit 段(③④)」差异率 74.43% > 部分阈值 15.00%（全页 78.34%）
- golden 复现: raw `3239593` B / sha `397ce09f3d6c…`；pixel sha `a9ff636f7dbe…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/image-lab.html spikes/parity/out/raw/image-lab.png 920 880`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/image-lab.html --app-root . --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/image-lab.png --width 920 --height 880 --timeout-ms 15000`
- 全页 diff: 差异像素 **634279** / 809600 = **78.34%**；最大Δ 255；平均Δ 56.38；SSIM 0.2493；bbox 0,0–920,880
- 区域「PNG+object-fit 段(③④)」`0,498,920,326` diff: 差异像素 **223219** / 299920 = **74.43%**；最大Δ 255；平均Δ 49.32；SSIM 0.3007；bbox 0,0–920,326
- 产物: [`spikes/parity/out/image-lab.diff.png`](../../spikes/parity/out/image-lab.diff.png) · [`spikes/parity/out/image-lab.side.png`](../../spikes/parity/out/image-lab.side.png) · [`spikes/parity/out/image-lab.png`](../../spikes/parity/out/image-lab.png)
- 日志: [`spikes/parity/out/image-lab.log`](../../spikes/parity/out/image-lab.log)（新引擎耗时 0.06s）

### inputs — UNSUPPORTED

- 页面: [`examples/inputs.html`](../../examples/inputs.html)（460×420，尺寸来源: explicit）
- 类别: `contrast` · 依赖: form, button, inline-css
- 特性: 初始态表单：4 个 <input>（预填/placeholder）+ 1 个 <button> + label/中文
- 已知差异/不支持: 表单控件/IME 不属于 M2（仅作对照）；C99 原生绘制 input 盒、占位文本与 button，预期新引擎不绘制或仅盒背景（尺寸取自 tools/reshoot_docs.c 460x420）
- 结论: **UNSUPPORTED** — 预期不支持（表单/IME 不在 M2）：全页差异率 26.51% > 部分阈值 15.00%
- golden 复现: raw `773343` B / sha `fe23aeeec544…`；pixel sha `f61bb6c88935…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/inputs.html spikes/parity/out/raw/inputs.png 460 420`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/inputs.html --app-root examples --wasm /private/tmp/hn-m1/engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/inputs.png --width 460 --height 420 --timeout-ms 15000`
- 全页 diff: 差异像素 **51211** / 193200 = **26.51%**；最大Δ 229；平均Δ 11.38；SSIM 0.7665；bbox 22,25–438,269
- 产物: [`spikes/parity/out/inputs.diff.png`](../../spikes/parity/out/inputs.diff.png) · [`spikes/parity/out/inputs.side.png`](../../spikes/parity/out/inputs.side.png) · [`spikes/parity/out/inputs.png`](../../spikes/parity/out/inputs.png)
- 日志: [`spikes/parity/out/inputs.log`](../../spikes/parity/out/inputs.log)（新引擎耗时 0.05s）

## 复现

```bash
# 1) 只用 C99 生成/校验 golden（每例跑两次验证可复现；写入 golden/、provenance.tsv、SHA256SUMS）
spikes/parity/run_parity.sh --golden-only

# 2) 默认：golden + 新引擎渲染 + diff + 本报告
spikes/parity/run_parity.sh

# 3) 复用现有 golden，只重跑新引擎与报告（M2 迭代常用）
spikes/parity/run_parity.sh --compare-only

# 4) 子集 / 自定义阈值 / 可配置路径
spikes/parity/run_parity.sh --only inline-flow,agent-card
spikes/parity/run_parity.sh --pass-threshold 0.01 --partial-threshold 0.10 --pixel-threshold 8
spikes/parity/run_parity.sh --host host/build/hn-host --engine engine/_build/wasm/release/build/cmd/engine/engine.wasm
```

说明：`out/` 为新引擎渲染、diff 可视化（`<name>.diff.png` 红=差异；`<name>.side.png` 左 C99/中新引擎/右 diff）、日志与 C99 raw 输出，已 gitignore；`golden/` 保留。C99 golden 原始 PNG 体积较大（约 0.5–3.2 MB/张），仓库中存的是 Pillow 无损重压版（逐像素一致，总计约 0.7 MB）；`--golden-only` 会重新校验。

---

## M1 差距解读（人工分析，2026-12-18 02:10 CST）

> 这一节不随 `run_parity.sh` 重跑更新；用于记录 M1 → M2 的起点、差异归因与优先级。

### 1. 基线读数（全部 10 例）

| 示例 | 类别 | M1 全页 >8 | 最大Δ | SSIM | 观察 |
|---|---|---|---|---|---|
| inline-flow | core | 19.63% | 227 | 0.6387 | 中文全部丢失；ASCII 片段错位/不换行；行内 b/i/span 被拆成块；高亮条/链接色可见 |
| theme | core | 23.86% | 237 | 0.7808 | 背景/渐变/圆角/双栏可见；中文丢、ASCII 残留；变量颜色部分生效 |
| message-card | core | 15.22% | 235 | 0.7446 | 渐变头像/按钮/卡片底色可见；中文丢；`margin-top:auto` 未把按钮压到底部 |
| agent-card | core | 100.00% | 255 | 0.0327 | **同名 CSS 未载** → 默认底 `#070A18` + 默认黑字，整页近黑；仅一条灰条 |
| webpage | core | 100.00% | 255 | 0.0180 | **`<link>` CSS 未载** → 整页近黑 |
| include-demo | core | 23.36% | 226 | 0.7460 | **include 已工作**（2 层嵌套、内联背景/渐变/圆角可见）；CJK 丢、ASCII 碎、行内/间距偏差 |
| ui-kit | core | 100.00% | 255 | 0.0138 | **`<link>` CSS 未载** → 整页近黑（无内联兜底） |
| showcase | core | 100.00% | 255 | 0.0323 | **同名 CSS 未载** → 整页近黑；PNG 头像也未解 |
| image-lab | partial | 78.34%（PNG 区 74.43%） | 255 | 0.2493 | 内联 CSS 生效：圆角盒/渐变/标题位置在；**8 张 PNG 全缺**（画占位）、GIF/Lottie 占位；中文丢 |
| inputs | contrast | 26.51% | 229 | 0.7665 | 内联 CSS 生效：底/标签/按钮色块在；**input 盒与值/placeholder 未绘制**；中文丢 |

M1 输出已留档于 `out/`（`<name>.png`、`<name>.side.png`、`<name>.diff.png`，gitignore；重跑会覆盖）。

### 2. 差异归因（对应 M2 范围）

1. **文本 / 字体 / CJK（P0）**
   - M1 `engine/cmd/engine/text.mbt` 是 8×12 单色 ASCII 位图（`bitmap_font.mbt`，仅 32..126）；**所有非 ASCII 字符被跳过**，无字体度量/shaping/fallback；`compute_and_paint` 直接 `draw_text` 位图。
   - 所有页面都以中文文本为主要内容（inline-flow / theme / message-card / include-demo 尤其纯文本）；即使盒布局一致，丢字也会造成大面积像素差（这几例的 15–24% 差异主要来自文本，而非盒布局）。
2. **行内布局 / 换行 / 基线（P0）**
   - M1 `engine/layout/layout.mbt` 只做 block/flex/absolute；注释明确"**不含 inline 流、文本自动换行**（单行；超宽不裁）"；文本节点是独立块，`b/i/span/a` 等行内元素没有行内盒/同行排布。
   - 表现：inline-flow 的段落不换行、行内片段错位；message-card 的行内 `<b>/<span>` 与正文分离；webpage 的列表/行内元素错位；include-demo 的图标+标题+徽标同行关系丢失；ui-kit 的 tag/kbd 行内排布缺失。
3. **外部 CSS（P0）**
   - M1 `engine/style/style.mbt` 只读内嵌 `<style>` 块；**没有** `<link rel=stylesheet>` 与同名 `.css` 的装载路径（`html/extract.mbt` 的 `stylesheet_links` 未被调用）。→ agent-card / webpage / ui-kit / showcase 100% 全黑。
   - C99 `hncore` 口径（本次实测）：**先找同名 `<stem>.css`**，找到就直接用；否则取**首个** `<link rel=stylesheet>`；一次只载一张表；`<link>` 的 href 相对文档目录（cwd 优先）。关键样本：
     - `agent-card.html` / `showcase.html`：**无 `<link>`**，靠同名 `agent-card.css` / `showcase.css`；
     - `webpage.html`：同名 `webpage.css` + `<link href="webpage.css">` 同时存在；
     - `ui-kit.html`：仅 `<link href="ui-kit-head.html">`——href 是 **`.html` 后缀的纯 CSS 片段**（无 `<style>` 包裹）。
   - 采集时 M2 已加 `hn:os/app::sidecar_css` + `stylesheets_links` 装载（`main.mbt` 中 sidecar 在前、`<link>` 在后、均先于 `<style>`）；host 侧尚待重建（本次基线因此改用 M1 host）。
4. **PNG 解码 / object-fit（P0）**
   - M1 `engine/render` 无 PNG 解码；`<img>` 取不到图像时不绘制（`image-lab` 盒子画占位底色；`showcase` 头像空白）。
   - `image-lab` 的 PNG+object-fit 区域（③④ 段，`0,498,920,326`）74.43% 差异：盒/圆角/背景/标题/文字在，8 张 PNG + 其固有尺寸决定的 contain/cover/none/fill 结果全缺；该区域是 M2 PNG 验收主指标。
5. **边框 / 阴影 / 背景图 / 多 stop 渐变 / opacity（P1）**
   - M1 已有：背景色、**2-stop 线性渐变**（`paint_bg_gradient` 只取首尾 stop）、圆角、opacity（`paint_bg` 内乘 alpha）；`include-demo` 的渐变/圆角可见。
   - M1 缺：**CSS border 描边**（style 已算 `border_width/border_color`，paint 未画）、**box-shadow**（style 已解析 `box_shadow`，paint 未用）、`background-image` 仅 linear-gradient；多 stop 渐变被压成首尾两色。
   - 影响：theme/message-card/agent-card/webpage/ui-kit/showcase 的卡片/按钮/标签边框；ui-kit `.kbd` 的 box-shadow；showcase 4 处 box-shadow 与 hero 的 **3-stop** 渐变（`#232b4d → #2b1f45 55% → #1b2233`）；webpage `.chip.hot + .chip { opacity:.5 }` 已部分生效。
6. **布局 / UA / 细节（P1，随 M2 暴露）**
   - inline-block（webpage chips、ui-kit tag/kbd/dot、showcase 头像）、百分数宽高（ui-kit 进度条/柱图、webpage `vw/vh/rem`）、`<pre>` 等宽与空白保留（ui-kit 代码块）、列表 marker/缩进（webpage `ol/ul`）、`margin-left:auto`/`margin-top:auto`（message-card 底部按钮、showcase topbar）、`overflow: scroll` 滚动容器初始裁剪（showcase `.list`）、`<button>` UA 缺省（agent-card/showcase/inputs）。
   - M1 默认文字色为 **black**、默认 body 底 `#070A18`；UA 样式表与 C99 是否一致需逐项对（button/input/ul/ol/pre/h1-h2/a/strong/em）。
7. **表单控件（M2 外，contrast）**
   - `inputs.html` 26.51%：M1 不绘制 `<input>`（背景盒、预填值、placeholder、`value` 文本）与 `<button>` 文本/居中；C99 会画输入框、占位文本与按钮。表单/IME 不在 M2，该例只作对照；M4 表单阶段再转为 core。
8. **GIF / Lottie / hn-md / hn-stream（M2 外）**
   - `image-lab` 的 GIF×4、Lottie×2 位于 PNG 区域之外（全页 78.34% 含它们）；M2 不含动画解码，全页差异属预期。
   - `agent-chat`（hn-md 直染 + hn-stream 跟随 + 外链 CSS + input）与 md-demo/fmt-demo 依赖直染管线，未选入 M2 集；`showcase` 替代之（同名 CSS + PNG + box-shadow + 多 stop 渐变 + 中文）。

### 3. 给 M2 的优先级建议

- **P0-1 文本/行内**：`hn:os/text`（CoreText shaping/raster）+ 引擎字形缓存；inline layout IFC（同行排布、换行、基线/`line-height`、空白折叠、`b/i/span/a` 继承样式、链接色/下划线）；先过 `inline-flow`（纯文本，无外部依赖），再看 `theme`/`message-card`/`include-demo`/`webpage`。
- **P0-2 外部 CSS**：sidecar 同名 `.css`（host 由 `--page` 推导，不受 `--app-root` 影响）+ `<link>`（`app-root` 相对；`ui-kit-head.html` 按文本 CSS 解析，不做 MIME 限制）；`showcase` 组合：`app_root=.`（`examples/assets/...`）且 sidecar 仍取 `examples/showcase.css`——sidecar 与 asset 两套解析不要互相绑定。
- **P0-3 PNG**：PNG 解码（IHDR 固有尺寸、RGBA、alpha）→ `<img>` + `object-fit: contain/cover/fill/none`；验收 `image-lab` 的 PNG 区域，再验 `showcase` 头像。
- **P1-4 边框/阴影/渐变/opacity**：四边 border（注意圆角裁剪）、box-shadow（至少 `0 dx dy blur rgba` 外阴影）、多 stop 线性渐变、`background-image`、opacity 继承/叠加；验收 `theme`/`message-card`/`agent-card`/`ui-kit`/`showcase`。
- **P1-5 布局/UA 细节**：inline-block、百分比宽高、列表 marker、`<pre>` 空白、button UA、flex `margin:auto`、`overflow` 裁剪。
- **P2 / M2 外**：`inputs`（表单/IME）、`image-lab` GIF/Lottie、`agent-chat`（hn-md/hn-stream）、`dashboard`/`overlay`/`transparent`（hx/position fixed/Lottie/mesh）。

### 4. 验收口径与风险提示

- **字体栈不同**：C99 用 FreeType + 系统字体栈（PingFang/Hiragino/STHeiti/Noto…，`hnsoft.c` 字体列表），M2 用 CoreText（`host/hn_text_macos.c` 计划）；CJK 字形轮廓、AA、字距、ascent/descent/行高可能不同。**即使布局完全正确，文本区像素差异也可能超过 2%**；默认 `PASS ≤ 2%` 对文本页偏严，建议 M2 首轮先看 `/8%` 或看"主区域 + SSIM + bbox"，再决定是否放宽 `--pass-threshold`（脚本可配）。可考虑后续补充几何/文本 bbox 对照（C99 `boxes`/`text` vs 新引擎）作为像素之外的证据。
- **C99 软光栅 vs MoonBit 软光栅**：AA/圆角/alpha 混合/渐变抖动/文本 gamma 舍入不同 → 边缘像素差异（阈值 >8 已过滤一部分）。
- **UA 样式表差异**：button/input/ul/ol/pre/h1-h2/a/strong/em 的缺省样式与 C99 对齐程度会直接体现在 agent-card、showcase、webpage、ui-kit、inputs。
- **外部 CSS 路径/顺序**：C99 是"同名优先、首个 link、仅一张"；M2 目前是"sidecar + 所有 link + style"叠加。本集每例只有一张外部表，顺序/重复不影响结果；若后续加多 CSS 示例需统一口径。`showcase`/`image-lab` 的 `examples/assets/...` 依赖 `--app-root .`（manifest 已标），其余例依赖 `--app-root examples`（含 include/CSS）。
- **初始态口径**：C99 `render` 不执行 `hx-*`/`sys://`（仅 daemon/rt 执行）；新引擎初始态同样不执行 → webpage 的 `…`、message-card 的空 `#live`、showcase 的静态列表可直接对。切勿用 hx 装载后的状态对比。
- **非确定/浮动**：C99 两次 raw PNG 逐字节一致（10/10，见 `golden/provenance.tsv`）；`HN_CLOCK=0`/`HN_RENDER_SCALE=1` 已固定；`hn:os/time` 不参与 headless 一帧。M2 若引入动画/时间采样，需同样固定。
- **勿改示例**：`showcase`/`image-lab` 的 `examples/assets/...` 是示例既有写法（C99 从仓库根跑时的 cwd fallback）；脚本用 `app_root` 适配，没有改示例。
