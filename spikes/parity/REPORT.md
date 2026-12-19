# M2 C99 静态对等报告（spikes/parity）

> 本文件由 `spikes/parity/run_parity.sh` 自动生成；重跑会覆盖。基线快照见 [`baseline-m1.md`](baseline-m1.md)。

- 生成时间: 2026-12-19 19:17:36 CST
- 分支/提交: `b128641`（工作树有 18 项未提交改动）
- 判定口径: 差异像素 = 任一 RGBA 通道差 > **8**；**PASS** ≤ 10.00%，**PARTIAL** ≤ 25.00%，否则 **FAIL**
- 尺寸: 页面 `<meta name="hn-window">` 或 manifest 显式表；`--app-root` 默认 `examples`（manifest 可覆盖为 `.`）
- Oracle: `dist/hncore-macos-arm64`（439 KB, sha256 d43ddef1e685…）
- 新引擎: `host/build/hn-host`（22179 KB, sha256 564961e58155…）+ `engine/_build/wasm/release/build/cmd/engine/engine.wasm`（596 KB, sha256 a8bcb4587ef2…）
- Golden: `golden/` 共 10 张 / 724 KB（C99 原尺寸；Pillow 无损重压，逐像素一致；每例渲染两次校验可复现，raw sha256 见 `golden/provenance.tsv`）
- 固定环境: `HN_CLOCK=0`、`HN_RENDER_SCALE=1`（C99 关动画/1x；新引擎仍传入）

## 摘要

- 用例: **10**（core 8 / partial 1 / contrast 1）
- 状态: **PASS** 2 · **PARTIAL** 7 · **FAIL** 1
- core 通过: 2/8（另有 PARTIAL 6）

| 示例 | 类别 | 尺寸 | 状态 | 全页 >8 | 区域 >8 | 最大Δ | 平均Δ | SSIM(全页) | 差异 bbox |
|---|---|---|---|---|---|---|---|---|---|
| inline-flow | core | 700×340 | PARTIAL | 17.34% | — | 228 | 9.66 | 0.6020 | 20,22–680,324 |
| theme | core | 760×480 | PASS | 8.90% | — | 228 | 5.09 | 0.8433 | 19,23–740,242 |
| message-card | core | 330×360 | PARTIAL | 23.42% | — | 235 | 12.45 | 0.7196 | 0,0–330,360 |
| agent-card | core | 360×520 | PARTIAL | 14.04% | — | 212 | 5.25 | 0.7961 | 17,17–342,434 |
| webpage | core | 520×600 | PARTIAL | 16.83% | — | 233 | 7.25 | 0.7391 | 0,15–520,579 |
| include-demo | core | 460×560 | PASS | 8.99% | — | 212 | 3.52 | 0.8099 | 15,16–444,384 |
| ui-kit | core | 920×900 | PARTIAL | 22.62% | — | 242 | 8.44 | 0.6436 | 0,24–920,821 |
| showcase | core | 920×620 | PARTIAL | 21.90% | — | 244 | 5.55 | 0.8000 | 12,0–903,620 |
| image-lab | partial | 920×880 | FAIL | 21.99% | 31.56%（PNG+object-fit 段(③④)） | 242 | 9.14 | 0.6597 | 12,22–889,855 |
| inputs | contrast | 460×420 | PARTIAL | 24.99% | — | 228 | 5.37 | 0.8181 | 21,25–438,275 |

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

### inline-flow — PARTIAL

- 页面: [`examples/inline-flow.html`](../../examples/inline-flow.html)（700×340，尺寸来源: explicit）
- 类别: `core` · 依赖: inline-css
- 特性: 行内 b/i/span/a · CJK 换行 · 基线/行高 1.8 · 行内高亮/圆角 · 纯文本无外部资源
- 已知差异/不支持: 纯文本用例，不依赖外部 CSS/图片；M2 文本+行内布局核心用例（尺寸取自 screenshots/inline-flow.png 1400x680 @2x）
- 结论: **PARTIAL** — 主指标（全页）差异率 17.34% 介于通过阈值 10.00% 与部分阈值 25.00% 之间
- golden 复现: raw `952478` B / sha `14e67059fd47…`；pixel sha `eed6f2d3c7c1…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/inline-flow.html spikes/parity/out/raw/inline-flow.png 700 340`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/inline-flow.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/inline-flow.png --width 700 --height 340 --timeout-ms 15000`
- 全页 diff: 差异像素 **41270** / 238000 = **17.34%**；最大Δ 228；平均Δ 9.66；SSIM 0.6020；bbox 20,22–680,324
- 产物: [`spikes/parity/out/inline-flow.diff.png`](../../spikes/parity/out/inline-flow.diff.png) · [`spikes/parity/out/inline-flow.side.png`](../../spikes/parity/out/inline-flow.side.png) · [`spikes/parity/out/inline-flow.png`](../../spikes/parity/out/inline-flow.png)
- 日志: [`spikes/parity/out/inline-flow.log`](../../spikes/parity/out/inline-flow.log)（新引擎耗时 0.09s）

### theme — PASS

- 页面: [`examples/theme.html`](../../examples/theme.html)（760×480，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: inline-css, css-vars, gradient
- 特性: CSS 变量 · flex 双栏 · 渐变按钮 · 边框/圆角 · 中文 · @media(max-width:600px)
- 已知差异/不支持: 初始态 760x480 不触发窄屏分支；transition 不参与静态态
- 结论: **PASS** — 主指标（全页）差异率 8.90% ≤ 通过阈值 10.00%；尺寸一致
- golden 复现: raw `1459858` B / sha `cb6db68382d8…`；pixel sha `be16b9fc60f8…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/theme.html spikes/parity/out/raw/theme.png 760 480`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/theme.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/theme.png --width 760 --height 480 --timeout-ms 15000`
- 全页 diff: 差异像素 **32458** / 364800 = **8.90%**；最大Δ 228；平均Δ 5.09；SSIM 0.8433；bbox 19,23–740,242
- 产物: [`spikes/parity/out/theme.diff.png`](../../spikes/parity/out/theme.diff.png) · [`spikes/parity/out/theme.side.png`](../../spikes/parity/out/theme.side.png) · [`spikes/parity/out/theme.png`](../../spikes/parity/out/theme.png)
- 日志: [`spikes/parity/out/theme.log`](../../spikes/parity/out/theme.log)（新引擎耗时 0.08s）

### message-card — PARTIAL

- 页面: [`examples/message-card.html`](../../examples/message-card.html)（330×360，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: inline-css, gradient, hx-ignored
- 特性: 中文 · 行内 b/span · 渐变头像 · flex 按钮 · 圆角/边框 · margin-top:auto 底部锚定
- 已知差异/不支持: hx-get/sys:// 属性初始态不执行（#live 为空）；:hover 不参与静态态
- 结论: **PARTIAL** — 主指标（全页）差异率 23.42% 介于通过阈值 10.00% 与部分阈值 25.00% 之间
- golden 复现: raw `475663` B / sha `5f125b427d5b…`；pixel sha `778647428e1f…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/message-card.html spikes/parity/out/raw/message-card.png 330 360`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/message-card.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/message-card.png --width 330 --height 360 --timeout-ms 15000`
- 全页 diff: 差异像素 **27828** / 118800 = **23.42%**；最大Δ 235；平均Δ 12.45；SSIM 0.7196；bbox 0,0–330,360
- 产物: [`spikes/parity/out/message-card.diff.png`](../../spikes/parity/out/message-card.diff.png) · [`spikes/parity/out/message-card.side.png`](../../spikes/parity/out/message-card.side.png) · [`spikes/parity/out/message-card.png`](../../spikes/parity/out/message-card.png)
- 日志: [`spikes/parity/out/message-card.log`](../../spikes/parity/out/message-card.log)（新引擎耗时 0.08s）

### agent-card — PARTIAL

- 页面: [`examples/agent-card.html`](../../examples/agent-card.html)（360×520，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:same-name, button, hx-ignored
- 特性: 同名 agent-card.css（C99 自动同载）· flex · 边框/圆角 · 中文 · 真实 <button>
- 已知差异/不支持: 页面无 <link>，C99 靠同名 .css 自动装载；新引擎需同口径（或由 host 提供文档路径）；<button> UA 样式需对齐；hx-get 不执行
- 结论: **PARTIAL** — 主指标（全页）差异率 14.04% 介于通过阈值 10.00% 与部分阈值 25.00% 之间
- golden 复现: raw `749443` B / sha `bb3b2fe7d409…`；pixel sha `40dd88a6030c…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/agent-card.html spikes/parity/out/raw/agent-card.png 360 520`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/agent-card.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/agent-card.png --width 360 --height 520 --timeout-ms 15000`
- 全页 diff: 差异像素 **26290** / 187200 = **14.04%**；最大Δ 212；平均Δ 5.25；SSIM 0.7961；bbox 17,17–342,434
- 产物: [`spikes/parity/out/agent-card.diff.png`](../../spikes/parity/out/agent-card.diff.png) · [`spikes/parity/out/agent-card.side.png`](../../spikes/parity/out/agent-card.side.png) · [`spikes/parity/out/agent-card.png`](../../spikes/parity/out/agent-card.png)
- 日志: [`spikes/parity/out/agent-card.log`](../../spikes/parity/out/agent-card.log)（新引擎耗时 0.08s）

### webpage — PARTIAL

- 页面: [`examples/webpage.html`](../../examples/webpage.html)（520×600，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:link, opacity, hx-ignored
- 特性: 外链 webpage.css · 语义标签(header/nav/ol/ul/blockquote/footer) · inline-flex · hsl/hex3/rgba/rem/vw · 相邻兄弟 opacity · 中文
- 已知差异/不支持: 依赖 <link> 外链 CSS；hx-get="sys://uptime" 初始态保持占位 …；表格为 div.row 模拟
- 结论: **PARTIAL** — 主指标（全页）差异率 16.83% 介于通过阈值 10.00% 与部分阈值 25.00% 之间
- golden 复现: raw `1248763` B / sha `b4f3c16b5302…`；pixel sha `612ef5cf4796…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/webpage.html spikes/parity/out/raw/webpage.png 520 600`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/webpage.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/webpage.png --width 520 --height 600 --timeout-ms 15000`
- 全页 diff: 差异像素 **52497** / 312000 = **16.83%**；最大Δ 233；平均Δ 7.25；SSIM 0.7391；bbox 0,15–520,579
- 产物: [`spikes/parity/out/webpage.diff.png`](../../spikes/parity/out/webpage.diff.png) · [`spikes/parity/out/webpage.side.png`](../../spikes/parity/out/webpage.side.png) · [`spikes/parity/out/webpage.png`](../../spikes/parity/out/webpage.png)
- 日志: [`spikes/parity/out/webpage.log`](../../spikes/parity/out/webpage.log)（新引擎耗时 0.09s）

### include-demo — PASS

- 页面: [`examples/include-demo.html`](../../examples/include-demo.html)（460×560，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: include, inline-css, gradient
- 特性: 3 条 <include> + 2 层嵌套（相对片段目录）· 内联样式 · 渐变/边框/圆角 · 中文
- 已知差异/不支持: include 相对路径须按文档/片段目录解析（engine/html 已有）；本页实际无图片（PNG 在 image-lab/showcase）
- 结论: **PASS** — 主指标（全页）差异率 8.99% ≤ 通过阈值 10.00%；尺寸一致
- golden 复现: raw `1031103` B / sha `de8c1bfb935e…`；pixel sha `b35b5f82756d…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/include-demo.html spikes/parity/out/raw/include-demo.png 460 560`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/include-demo.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/include-demo.png --width 460 --height 560 --timeout-ms 15000`
- 全页 diff: 差异像素 **23149** / 257600 = **8.99%**；最大Δ 212；平均Δ 3.52；SSIM 0.8099；bbox 15,16–444,384
- 产物: [`spikes/parity/out/include-demo.diff.png`](../../spikes/parity/out/include-demo.diff.png) · [`spikes/parity/out/include-demo.side.png`](../../spikes/parity/out/include-demo.side.png) · [`spikes/parity/out/include-demo.png`](../../spikes/parity/out/include-demo.png)
- 日志: [`spikes/parity/out/include-demo.log`](../../spikes/parity/out/include-demo.log)（新引擎耗时 0.08s）

### ui-kit — PARTIAL

- 页面: [`examples/ui-kit.html`](../../examples/ui-kit.html)（920×900，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:link, shadow, inline-block, pre, gradient
- 特性: 外链 ui-kit-head.html（纯 CSS 片段）· 复杂 flex/inline-block · 等宽 <pre> · 进度条/柱图 · 边框/渐变 · .kbd box-shadow · 中文
- 已知差异/不支持: 依赖 <link> 外链 CSS；无同名 ui-kit.css；片段以 .html 后缀提供（内容是纯 CSS）；布局面广（百分比宽高、inline-block、flex）
- 结论: **PARTIAL** — 主指标（全页）差异率 22.62% 介于通过阈值 10.00% 与部分阈值 25.00% 之间
- golden 复现: raw `3313218` B / sha `e0cecae19242…`；pixel sha `f4846ca1c676…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/ui-kit.html spikes/parity/out/raw/ui-kit.png 920 900`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/ui-kit.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/ui-kit.png --width 920 --height 900 --timeout-ms 15000`
- 全页 diff: 差异像素 **187310** / 828000 = **22.62%**；最大Δ 242；平均Δ 8.44；SSIM 0.6436；bbox 0,24–920,821
- 产物: [`spikes/parity/out/ui-kit.diff.png`](../../spikes/parity/out/ui-kit.diff.png) · [`spikes/parity/out/ui-kit.side.png`](../../spikes/parity/out/ui-kit.side.png) · [`spikes/parity/out/ui-kit.png`](../../spikes/parity/out/ui-kit.png)
- 日志: [`spikes/parity/out/ui-kit.log`](../../spikes/parity/out/ui-kit.log)（新引擎耗时 0.13s）

### showcase — PARTIAL

- 页面: [`examples/showcase.html`](../../examples/showcase.html)（920×620，尺寸来源: meta hn-window）
- 类别: `core` · 依赖: css:same-name, png, shadow, gradient, button, hx-ignored
- 特性: 同名 showcase.css · 4 张 PNG 头像 · 多层 gradient · 4 处 box-shadow · 边框/圆角 · 侧栏/卡片/滚动列表 · 中文 · <button>
- 已知差异/不支持: 同名 CSS 自动装载；src="examples/assets/…" 按仓库根解析（app_root=.，与文档目录不同）；.list 滚动容器初始态在顶端；hx-get 不执行；<button> UA 样式
- 结论: **PARTIAL** — 主指标（全页）差异率 21.90% 介于通过阈值 10.00% 与部分阈值 25.00% 之间
- golden 复现: raw `2282458` B / sha `8c86058876bc…`；pixel sha `83dd45fc73c5…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/showcase.html spikes/parity/out/raw/showcase.png 920 620`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/showcase.html --app-root . --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/showcase.png --width 920 --height 620 --timeout-ms 15000`
- 全页 diff: 差异像素 **124893** / 570400 = **21.90%**；最大Δ 244；平均Δ 5.55；SSIM 0.8000；bbox 12,0–903,620
- 产物: [`spikes/parity/out/showcase.diff.png`](../../spikes/parity/out/showcase.diff.png) · [`spikes/parity/out/showcase.side.png`](../../spikes/parity/out/showcase.side.png) · [`spikes/parity/out/showcase.png`](../../spikes/parity/out/showcase.png)
- 日志: [`spikes/parity/out/showcase.log`](../../spikes/parity/out/showcase.log)（新引擎耗时 0.13s）

### image-lab — FAIL

- 页面: [`examples/image-lab.html`](../../examples/image-lab.html)（920×880，尺寸来源: meta hn-window）
- 类别: `partial` · 依赖: png, gif, lottie, inline-css
- 特性: 8 张 PNG + object-fit(contain/cover/fill/none) · 中文说明；GIF×4、Lottie×2 位于区域外
- 已知差异/不支持: M2 明确不含 GIF 动图与 Lottie → 全页 diff 含不支持区；主判定只看 PNG/object-fit 区域（③④ 两段，不含底部说明）；HN_CLOCK=0 时 GIF/Lottie 取第 0 帧
- 结论: **FAIL** — 主区域「PNG+object-fit 段(③④)」差异率 31.56% > 部分阈值 25.00%（全页 21.99%）
- golden 复现: raw `3239593` B / sha `397ce09f3d6c…`；pixel sha `a9ff636f7dbe…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/image-lab.html spikes/parity/out/raw/image-lab.png 920 880`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/image-lab.html --app-root . --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/image-lab.png --width 920 --height 880 --timeout-ms 15000`
- 全页 diff: 差异像素 **178007** / 809600 = **21.99%**；最大Δ 242；平均Δ 9.14；SSIM 0.6597；bbox 12,22–889,855
- 区域「PNG+object-fit 段(③④)」`0,498,920,326` diff: 差异像素 **94659** / 299920 = **31.56%**；最大Δ 242；平均Δ 10.27；SSIM 0.5841；bbox 25,0–889,326
- 产物: [`spikes/parity/out/image-lab.diff.png`](../../spikes/parity/out/image-lab.diff.png) · [`spikes/parity/out/image-lab.side.png`](../../spikes/parity/out/image-lab.side.png) · [`spikes/parity/out/image-lab.png`](../../spikes/parity/out/image-lab.png)
- 日志: [`spikes/parity/out/image-lab.log`](../../spikes/parity/out/image-lab.log)（新引擎耗时 0.17s）

### inputs — PARTIAL

- 页面: [`examples/inputs.html`](../../examples/inputs.html)（460×420，尺寸来源: explicit）
- 类别: `contrast` · 依赖: form, button, inline-css
- 特性: 初始态表单：4 个 <input>（预填/placeholder）+ 1 个 <button> + label/中文
- 已知差异/不支持: 表单控件/IME 不属于 M2（仅作对照）；C99 原生绘制 input 盒、占位文本与 button，预期新引擎不绘制或仅盒背景（尺寸取自 tools/reshoot_docs.c 460x420）
- 结论: **PARTIAL** — 对照例：全页差异率 24.99% ≤ 部分阈值 25.00%（表单控件部分接近）
- golden 复现: raw `773343` B / sha `fe23aeeec544…`；pixel sha `f61bb6c88935…`；deterministic=`yes`
- C99: `HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/inputs.html spikes/parity/out/raw/inputs.png 460 420`
- 新引擎: `HN_CLOCK=0 host/build/hn-host --page examples/inputs.html --app-root examples --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out spikes/parity/out/inputs.png --width 460 --height 420 --timeout-ms 15000`
- 全页 diff: 差异像素 **48287** / 193200 = **24.99%**；最大Δ 228；平均Δ 5.37；SSIM 0.8181；bbox 21,25–438,275
- 产物: [`spikes/parity/out/inputs.diff.png`](../../spikes/parity/out/inputs.diff.png) · [`spikes/parity/out/inputs.side.png`](../../spikes/parity/out/inputs.side.png) · [`spikes/parity/out/inputs.png`](../../spikes/parity/out/inputs.png)
- 日志: [`spikes/parity/out/inputs.log`](../../spikes/parity/out/inputs.log)（新引擎耗时 0.07s）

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

