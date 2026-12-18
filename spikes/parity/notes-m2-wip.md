# M2-WIP 对等观察（临时笔记，非门槛）

> 时间：2026-12-18 02:19 CST（对象：`REPORT.md` **02:17:17** 运行，host `2706aefc…`、engine `f46d7f34…`；下表为 02:17 读数，括号内为 02:14 上一轮）。
> M2 仍在迭代，数字会变；本文只记录可复现的根因线索与优先级，供 lead 参考，**不属于 golden/脚本契约**。
> 02:17 进展：**inline-block/inline-flex 口径已修**——`agent-card` 按钮蓝区 `(36,35)–(142,352)` vs gold `(37,39)–(144,357)`、`inputs` 按钮 `(22,206)–(110,247)` vs gold `(23,224)–(111,262)`、`webpage` `.chip.hot` 变为行内 pill `(168,138)–(214,164)`；`agent-card` 23.03→14.22%、`webpage` 21.56→17.56%、`inputs` 28.56→24.83%。`ui-kit`/`image-lab` 仍 78.6%（主题未注入）。
> 02:19 又一轮（host `219543f4…`、engine `f46d7f34…`）：theme 8.68→**6.99%**、include-demo 8.75%、agent-card 14.30%、webpage 17.82%、message-card 22.88%、inline-flow 16.95%、showcase 34.34%、image-lab 78.60%、ui-kit 78.62%；**最新数字以 `REPORT.md` 为准**，下列归因/证据仍适用。
> 本轮未改 engine/host/examples；只读分析 + 重跑 `spikes/parity/run_parity.sh`。

## 1. 当前读数（02:14）

| 示例 | 全页 >8 | 状态 | 主因（详见下） |
|---|---|---|---|
| inline-flow | 17.06% | FAIL | C 字体口径/断行 + AA（文本页底线） |
| theme | 8.68% | PARTIAL | 仅字体/AA/边框边缘（结构已对齐） |
| message-card | 22.68% | FAIL | 字体/行高导致按钮 y +25px；无外部 CSS/按钮是 div |
| agent-card | 14.22%（02:14: 22.05%） | PARTIAL | 按钮宽已对齐（B 修复）；余字体/行高（卡底 419 vs gold 432） |
| webpage | 17.56%（02:14: 21.22%） | FAIL | inline-flex chips 已修；余列表 marker 缺 + 行项/页脚被挤下 + 字体 |
| include-demo | 8.65% | PARTIAL | 仅字体/AA/边框边缘（include/渐变/圆角已对齐） |
| ui-kit | 78.63% | FAIL | **A hn-theme 未注入**（透明 57.9%）+ 布局重叠（合成到主题底后 ~29%） |
| showcase | 34.42% | FAIL | 多 stop 渐变（hero）+ 头像/圆角/阴影 + 字体导致 y 位移 |
| image-lab | 78.59%（PNG 区 75.75%） | FAIL | **A 透明 60.3%** + 字体 + ③④ 区布局/说明段入区；PNG 解码已工作 |
| inputs | 24.83%（02:14: 28.56%） | UNSUPPORTED | M2 外：input 盒/值未画；按钮已按 auto 宽（y 仍偏 -18px） |

## 2. 高杠杆问题与证据

### A. `hn-theme` 令牌/主题 CSS 未注入（ui-kit / image-lab 的 78% 主因）

- C99 `Sources/CHtmlNative/hn_theme.c`：`<meta name="hn-theme" content="dark|light">` 会注入整套主题 CSS：
  - `:root, body` 令牌：`--accent #4f7cff`、`--accent-2 #7a9bff`、`--bg #0f1218`、`--card #171c26`、`--line #262e3d`、`--ink #e8eaf0`、`--dim #8a93a8`（light 一套对应值）；
  - `html, body { margin:0; width:100%; height:100%; background: var(--bg); color: var(--ink); font-size:13; line-height:1.55 }`；
  - UA 覆盖：`h1 20 / h2 16 / p / ul,ol,li / a / code / blockquote / hr / strong / .card { box-shadow: 0 2 10 … } / input…` 等。
- 新引擎只在 `engine/html/manifest.mbt` 解析了 `hn-theme`，**style/cmd 未使用**（grep 无消费点）→ 两页 `var(--bg)`/`var(--ink)`/`--accent-2` 无值：
  - `ui-kit.html` 页面本身没有 body 背景，全靠主题 → 新输出透明（alpha=0 占 57.9%）；
  - `image-lab.html` `#page { background: var(--bg) }`、`h1 color: var(--ink)`、`h2 color: var(--accent-2)` 无 fallback → 透明（alpha=0 占 60.3%）。
- 证据（把新输出合成到 golden 主题底 `#0f1218` 后重算）：ui-kit 78.63% → **29.19%**；image-lab 78.59% → **21.71%**（PNG 区域 02:11 为 75.75% → 32.76%）。image-lab 的头图文字/卡片/PNG 其实都在，大量差异只是透明底 + 缺主题令牌/主题 UA 规则（`.card` 阴影等）。
- 建议：把 C99 `DARK_CSS`/`LIGHT_CSS` 的令牌 + `html, body` 基础（bg/color/height 100%/font-size 13/line-height 1.55）注入；主题 UA 覆盖（h1/h2/p/ul/ol/li/a/code/blockquote/hr/.card shadow/input）也一并对齐；顺带保证 `body` 缺省底不透明（或 host 侧按主题/默认填底）。**优先级最高、收益最大**。

### B. `inline-block` / `inline-flex` 被当块级（**02:17 已修**；保留记录供核对）

- `engine/cmd/engine/style_adapter.mbt:30-38`：`display_for_layout` 把 `inline-block` → `"block"`、`inline-flex` → `"flex"`；`:84` 的 `inline: cs.display == "inline"` 只认纯 `inline`。
- `engine/layout/inline.mbt:380-407`：`is_inline_start`/`is_inline_level` 只看 `st.inline`。
- 后果：UA 的 `input, button, textarea, img… { display: inline-block }` 形同虚设；按钮在块流/flex column（`align-items: stretch`）里被拉满宽；`webpage` 的 `.chip { display: inline-flex }` 每枚占满一行。
- 02:14 证据（颜色区 bbox，golden vs new）：
  - `agent-card` `<button class="ok">`：蓝区 gold `(37,39)–(144,357)`（含头像；按钮 auto 宽）vs new `(36,35)–(324,352)` → 按钮拉满 324px；卡片底 gold y=432 vs new y=419（卡矮 13px，受按钮/行高影响）。
  - `inputs` 按钮：gold `(23,224)–(111,262)` vs new `(22,172)–(438,213)` → 满宽 + 上移。
  - `webpage` `.chip.hot`：new `(18,210)–(502,236)` 整行；golden 是行内小 pill（4 枚一行）。
- 02:17 复测：`agent-card` 按钮蓝区 `(36,35)–(142,352)` ≈ gold `(37,39)–(144,357)`；`inputs` 按钮 `(22,206)–(110,247)` vs gold `(23,224)–(111,262)`（宽已对，y 仍 -18px）；`webpage` `.chip.hot` `(168,138)–(214,164)` 已是行内 pill。→ B 的布局根因已消除；余下是字体/行高/列表 marker/表单。

### C. C99 字体口径 vs M2 CoreText（文本页 8–23% 的“底线”）

- C99 `hnsoft.c`：**单一 FreeType face**（`FONT_PATHS` 首个 `PingFang.ttc`；Latin+CJK 都走 PingFang），**忽略 `font-family`/`weight`/`italic`**（无粗体/斜体合成；`hnsoft_measure` 用 FreeType advance）。
- M2 `host/hn_text_macos.c`：CoreText；`system` → SF Pro + PingFang fallback，`monospace` → Menlo，weight/italic 生效；shaping 正确。
- 证据：
  - `inline-flow` 17.06%：断行点不同（段 1 C99 在“高亮的行内代码片段,”后断，M2 在“然后 又回到普”后断；高亮块 bbox gold x=465 vs new x=444）；C99 的“加粗/斜体”实际不粗不斜，M2 生效；整页差异基本是字形栅格 + 断行。
  - `ui-kit` 的 `<pre>`/`.kbd`：C99 也是 PingFang（非等宽），M2 用 Menlo → 代码块字符宽度/位置整体不同。
  - `theme` 8.68% / `include-demo` 8.65%：结构、颜色、圆角、渐变已对齐；剩余几乎全是字体栅格/AA + 1px 边框边缘 → **当前口径下文本页 ~8–9% 是“字体底线”**。
- 选项（需拍板）：
  1. 为数值对等向 C99 靠：`system`/缺省 → `PingFang SC`；`monospace` 也回退 PingFang（优先断行/宽度对齐，牺牲等宽语义）；weight/italic 是否忽略（C99 不合成）；
  2. 保留 M2 正确排版（SF/Menlo/粗斜体），接受文本页差异；**文本页单独阈值**（如 PASS ≤ 10–12% / PARTIAL ≤ 20%，或看 SSIM/文本 bbox）而非统一 2%。
- 建议：先做 `system` → `PingFang SC`（不改 mono/weight/italic）看断行能降多少；其余靠阈值/口径。当前默认 PASS 2% 对任何含文本页都不现实；`theme`/`include-demo` 停在 8.6–8.7% 就是证据。

### D. `ui-kit` 布局（主题之外）

- 主题修后预计 ~29%；当前新输出内容明显重叠/压缩在左半（截图可见多列挤在一起、`<pre>` 与卡片重叠、右侧大片空），需要单独查：
  - `.cols { display:flex; gap:16 }` + `.c-chat{flex:11}` / `.c-tool{flex:9}` / `.c-code{flex:12}` / `.c-metric{flex:9}` 的 flex-grow 分配与 `min-width`/内容宽度；
  - `<pre>` 不换行/宽度撑开、`overflow` 裁剪；
  - `.tag`/`.kbd`/`.dot` 的 inline-block；`.bar-mini` 高度百分比/底部对齐；`.progress` 宽度百分比；
  - 主题里的 `card` 阴影、`border-left` 等。
- 建议：a+b 修完后再看 ui-kit；优先查 `.cols` 子项宽度与 `pre`。

### E. `webpage`（17.56%；02:14: 21.22%）

- 已对齐：背景、标题、正文、颜色、链接/代码/引用块样式基本在；**02:17 chips 已修为行内 pill**（`.chip.hot` bbox `(168,138)–(214,164)`）。
- 差异：
  - `ol/ul` 无 marker（C99 有 `1./2./3.` 与圆点；C99 用 `li::marker` 主题色，M2 未画 marker）；
  - 整体偏高：行项下移到视口底部，第三行（组件生态层）与页脚被挤出 600px；C99 三行与页脚均可见（C99 `风险与行动` 段约 y≈300–360、footer≈575；M2 行项约 y≈520–600）；
  - `hr` 视觉更粗/颜色不同；字体/断行。
- 建议：列表 marker + `hr` 线宽；再对行高/断行（`li` line-height 1.5 与字体度量）与 `.row` flex 高度，把行项/页脚拉回 C99 位置。

### F. `showcase`（34.42%）

- 结构已接近：侧栏、hero、统计、成员卡、头像 PNG、列表、按钮、阴影都在；差异来源：
  - **hero 三 stop 渐变被压成首尾两色**（`#232b4d → #2b1f45 55% → #1b2233`）；C99 hero 中心 `(38,37,73)` vs new `(33,41,70)`；`paint_bg_gradient` 只取 first/last（`style_adapter.mbt:104` 附近）；
  - 成员卡/列表纵向位移：列表行 gold 起 y≈430、new y≈397；hero/成员卡高度受字体行高/断行影响；`member`/列表卡片背景在采样点错位；
  - 头像：PNG 已解码，但圆角裁剪/尺寸/位置/阴影细节有差（diff 红圈）；
  - 文本字体/粗体/行高；box-shadow 边缘；`nav-item.active`/按钮渐变。
- 建议：多 stop 渐变（至少 3 stop + 位置百分比）；核对 `img` 固定宽高 + `border-radius` 裁剪 + 阴影；再靠字体/行高收敛 y 位移。

### G. `image-lab`（78.59% / PNG 区 75.75%）

- **PNG 解码已工作**：`--verbose` 看到 `trace-shot.png`（53KB，分两次读满）、`trace-chart.png`、`chart.png` 均加载；合成后图片可见，object-fit contain/cover/fill/none 四种行为都能看出差异。
- 差异主因：
  1. A：透明 60.3% + 主题令牌/主题 UA（`.card` 阴影等）；
  2. ③④ 区布局：M2 卡片/条更矮、整体上移，底部说明文字（C99 在 y≈838、区域外）进入 M2 的 `0,498,920,326` 区域；`.fitcard 214x146`/`.fitbox 188x96`/`.sbox 128x78`/`box-sizing`/border 需核对；`.strip` flex 宽度/`gap`；
  3. 字体/断行。
- 合成后全页 21.71%、PNG 区 32.76%（02:11 数据）；修 A + 区域布局后应显著下降。
- 建议：先 A；再查 `.fitcard`/`.sbox`/`.strip` 的固定尺寸与 border-box（含 1px border 是否挤占内容）、`object-fit:none` 居中；确认底部说明落回 y>824 后再评判区域。

### H. `message-card`（22.68%）与 `agent-card`（14.22%）

- `message-card`：
  - 无外部 CSS（内联）；渐变头像、卡片底、圆角、按钮色块都在；
  - 按钮行 gold y=147–180 vs new y=172–208（**+25px**；dismiss bbox 同）；foot 更低 → 文本区（body 1.7 行高/字体/断行）累计高约 25px；
  - 头像/文字/按钮宽度接近；`margin-top:auto` 未把按钮压到底（两侧都没到底，行为一致）。
  - 建议：核对 `line-height` 计算（1.7 × 12px = 20.4 → 行高取整?）与字体 ascent/descent；C99 line-height 语义（行盒高度）可能不同；断行位置。
- `agent-card`：
  - 同名 CSS 已加载（深底、卡片、圆角、渐变头像、按钮色都在）；02:17 按钮宽已对齐（B 修复）后差异 = 卡高 419 vs 432（字体行高/按钮 UA padding-border）+ 字体 + 按钮 y；
  - 建议：对 button 的 UA padding/边框/行高（C99 UA button：`padding 5 14; border 1 solid; border-radius 5`，页面 CSS 覆盖 padding 9 14、border-radius 8，border 仍来自 UA；比对 golden 按钮边缘）与 body/卡片行高。
- `theme`/`include-demo`（8.7%）：结构已对齐，**作为字体/AA 底线参考**，不必再追结构差异。

### I. `inputs`（24.83%；02:14: 28.56%；M2 外）

- 按钮 auto 宽已修（02:17 bbox `(22,206)–(110,247)` vs gold `(23,224)–(111,262)`，y 仍偏 -18px）；
- **input 盒/预填值/placeholder 仍未绘制**（4 个 `<input>`）；label 中文正常；“宽度/高度/备注”因缺 input 盒而挤成行；待 M4 表单阶段再转 core。

## 3. 建议顺序（收益/成本）

1. **A `hn-theme` 主题注入**（令牌 + html/body 基础 + 主题 UA 覆盖）→ 预期 ui-kit 78.6→~29、image-lab 78.6→~22，且输出不透明；同时解决主题 `.card` 阴影/heading/p 等。**当前最大单项收益**。
2. ~~B inline-block/inline-flex~~ 02:17 已修（agent-card 14.22 / webpage 17.56 / inputs 24.83）；余 `ui-kit` tags/kbd 等随主题后再看。
3. **C 字体口径拍板** + 文本页阈值：`theme`/`include-demo` 的 ~8.6% 是字体/AA 底线；若追数值，先 `system→PingFang SC`；否则建议文本页 PASS ≤ 10–12% / PARTIAL ≤ 20%（或加几何/文本 bbox 对照）。
4. **webpage/message-card/agent-card 垂直细节**：列表 marker、`hr`、行项/页脚 y 位移、body line-height 1.6/1.7 的像素行高、button UA；showcase 多 stop 渐变/头像/阴影；image-lab ③④ 区布局。
5. **ui-kit 布局**（主题修后 ~29%）：`.cols` flex 分配、`pre`、inline-block tags/kbd、百分比宽高。
6. **表单/M2 外**：inputs、GIF/Lottie、hn-md/hn-stream。

## 4. 备注

- 数值来自 02:17 `REPORT.md`（02:14 对比见括号）；`out/*.side.png` / `*.diff.png` 可看每例叠加图（`out/` 已 gitignore，重跑会更新）。
- 我未改 `engine/`、`host/`、`examples/`、C99 或 dist；只写 `spikes/parity/`。
- 若 lead 调整了 `hn-theme`/字体/阈值，直接 `spikes/parity/run_parity.sh --compare-only` 即可刷新本报告（golden 不需要重跑）。
