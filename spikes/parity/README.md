# spikes/parity/ — M2 C99 静态对等基准

> 分支 `feat/moonbit-wasm-engine` · 2026-12-18 · 所有者：parity-harness（写范围仅 `spikes/parity/`）
> 目标：用 C99 引擎做 oracle，对 8–10 个无 `<script>` 示例做 **golden PNG + 新引擎渲染 + 逐像素 diff + 自动报告**；先固定初始态（无网络 / 无 GIF / 无 Lottie / 无 Canvas / 无 3D / 无表单交互）。

## 当前状态（一眼看）

| 文件 | 内容 |
|---|---|
| [`REPORT.md`](REPORT.md) | **最新一次运行**的自动报告（脚本重跑会覆盖） |
| [`baseline-m1.md`](baseline-m1.md) | M1（M2 实现前）基线快照 + M1 差距解读/优先级（历史对照） |
| [`notes-m2-wip.md`](notes-m2-wip.md) | M2 进行中的只读观察（主题/字体/按钮等根因线索，临时笔记） |
| `golden/` | 10 张 C99 golden（原尺寸、Pillow 无损重压、逐像素一致，共约 724 KB） |
| `out/` | 新引擎渲染、`<name>.diff.png`（红=差异）、`<name>.side.png`（左 C99/中新引擎/右 diff）、日志、C99 raw（已 gitignore） |

- **Oracle 已确认可用**：`dist/hncore-macos-arm64 render` 全部出图；每例连跑两次 raw PNG 逐字节一致（`deterministic=yes`）。
- **Golden 已生成并复现校验**：10/10，`golden/SHA256SUMS` 可用 `shasum -a 256 -c` 校验；`golden/provenance.tsv` 记录 raw/pixel/file 三套 sha256。
- **M1 基线**：core 0/8 PASS、9 FAIL、inputs UNSUPPORTED；详见 `baseline-m1.md`。
- **M2 进行中**：`REPORT.md` 在 lead 侧已重跑（见 `notes-m2-wip.md`）；当前工作树中 `engine.wasm` 与 `host/build/hn-host` 可能随时被重建，重跑前后请以报告里的 sha256 为准。

## 用法

```bash
# 1) 只生成/校验 golden（C99；每例跑两次验可复现；写 golden/、provenance.tsv、SHA256SUMS）
spikes/parity/run_parity.sh --golden-only

# 2) 默认：golden + 新引擎渲染 + diff + REPORT.md
spikes/parity/run_parity.sh

# 3) 复用 golden，只跑新引擎 + 报告（M2 迭代最常用）
spikes/parity/run_parity.sh --compare-only

# 4) 子集 / 自定义阈值 / 自定义路径
spikes/parity/run_parity.sh --only inline-flow,agent-card
spikes/parity/run_parity.sh --pass-threshold 0.01 --partial-threshold 0.10 --pixel-threshold 8
spikes/parity/run_parity.sh --host host/build/hn-host \
  --engine engine/_build/wasm/release/build/cmd/engine/engine.wasm

# 5) 其它
spikes/parity/run_parity.sh --list
spikes/parity/run_parity.sh --help
```

- `run_parity.sh` 是薄入口（检查 Python/PIL/numpy 后转 `parity.py`）；全部逻辑在 `parity.py`（PIL + numpy，无 scipy/skimage 依赖）。
- **退出码**：`0` = 流程完成且报告已写（即使有 PASS/PARTIAL/FAIL 差异）；`1` = 致命（oracle/manifest/golden 缺失、参数错误）；`2` = 有 ERROR/SKIP（新引擎 host/engine 缺失或渲染失败），**报告仍会写出**。
- 默认路径可用环境变量 `HN_HOST` / `HN_ENGINE` / `HN_ORACLE` 覆盖；相对路径按仓库根解析。
- 固定环境：`HN_CLOCK=0`、`HN_RENDER_SCALE=1`（C99 关动画/1x；新引擎同样传入，当前不读也无害）。
- 依赖：`python3` + `Pillow` + `numpy`；C99 oracle `dist/hncore-macos-arm64`；新引擎 `host/build/hn-host` + `engine/_build/wasm/release/build/cmd/engine/engine.wasm`。
- 新引擎缺失时不会崩：打印**修复提示**（`host/build.sh` / `cd engine && moon build --target wasm --release`），报告写出 SKIP 行并退出 2；`--golden-only` 不需要 host/engine。
- 新引擎渲染失败（rc≠0/超时/无 PNG）会写 ERROR 行 + `out/<name>.log`，其余例继续跑，报告仍生成。

### 判定口径

- 差异像素 = 任一 RGBA 通道绝对差 **> `--pixel-threshold`（默认 8）**；报告给出差异像素数/比例、最大Δ、平均Δ、SSIM、差异 bbox。
- 状态：
  - **PASS**：主指标差异率 ≤ `--pass-threshold`（默认 0.02 = 2%），尺寸一致；
  - **PARTIAL**：介于 pass 与 `--partial-threshold`（默认 0.15 = 15%）之间；
  - **FAIL**：> partial，或尺寸不一致（尺寸不一致时不做逐像素 diff）；
  - **UNSUPPORTED**：`contrast` 类（M2 范围外）预期不对齐且差异 > partial；
  - **ERROR / SKIP**：新引擎渲染/对比失败，或 host/engine 缺失。
- `partial` 类（`image-lab`）以 `manifest.tsv` 的 `region`（`0,498,920,326`，PNG+object-fit 段）为主判定：区域 ≤ pass → PARTIAL（因为 GIF/Lottie 区域外预期不支持）；区域 > partial → FAIL；全页 ≤ pass 才 PASS。
- SSIM：灰度（0.299/0.587/0.114 亮度，忽略 alpha），8×8 均匀窗，自实现；仅作辅助参考。
- 阈值可用 `--pass-threshold` / `--partial-threshold`（支持 `0.02` 或 `2%`）与 `--pixel-threshold` 调整；报告头部会写明当次口径。

### 产物与可视化

- `golden/<name>.png`：C99 输出（原尺寸）。**提交的是 Pillow 无损重压版**：C99 原始 PNG 约 0.5–3.2 MB/张，重压后 24–178 KB/张（逐像素一致，已由脚本校验；总 724 KB < 3 MB 预算）。
- `golden/provenance.tsv`：`raw_png_sha256`（C99 原始字节）、`pixel_sha256`（RGBA 像素）、`golden_file_sha256`、`raw_bytes`、`golden_bytes`、`deterministic`。
- `golden/SHA256SUMS`：golden 文件校验和（在 `golden/` 内 `shasum -a 256 -c SHA256SUMS`）。
- `out/<name>.png`（新引擎）、`out/<name>.diff.png`（红=差异像素；其余为 C99 压暗 28%）、`out/<name>.side.png`（左 golden / 中新引擎 / 右 diff，顶部有标签）、`out/<name>.log`（新引擎命令/耗时/stdout/stderr）、`out/raw/<name>.png`（C99 原始输出）。
- `REPORT.md`：自动生成，含：运行环境/文件 sha、阈值、摘要计数、总表（全页/区域差异率、最大Δ、平均Δ、SSIM、bbox）、依赖与已知不支持、逐例命令与统计/结论、复现命令。
- **失败也出报告**：新引擎缺失/渲染失败/部分例出错时仍写报告；`--golden-only` 校验失败时退出 1 并保留旧 golden/报告。

### 重跑与复现

```bash
# 验证 golden 可复现（两次 C99 raw 逐字节比较；已与 golden 像素对比，不会无谓改写）
spikes/parity/run_parity.sh --golden-only
# M2 迭代：golden 不变，只重跑新引擎与报告
spikes/parity/run_parity.sh --compare-only
# 只重跑某一例（注意：REPORT.md 会变成仅含该子集；全量再跑即恢复）
spikes/parity/run_parity.sh --compare-only --only agent-card
```

- `--golden-only` 每次都把每例渲染两次：raw sha 相同 → `deterministic=yes`；raw 不同但像素相同 → `pixels-only`；像素不同 → `NO` 并告警/退出 1。
- 若 golden 已有且像素一致 → 保留原文件（`unchanged`，避免无谓二进制 churn）；像素变化 → 覆盖（`updated`）并在 stdout 提示。`provenance.tsv`/`SHA256SUMS` 同步更新。
- `--only` 子集生成 golden 时，其余 golden 的 provenance 保留；`SHA256SUMS` 始终覆盖 `golden/` 中现有全部 PNG。
- C99 raw sha 与 pixel sha 已记录在 `provenance.tsv`；即使未来 Pillow 版本改变压缩字节，`pixel_sha256` 仍是稳定锚点。

## C99 oracle 说明

- 实际命令（仓库根执行，10/10 成功）：

  ```bash
  HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/<page>.html spikes/parity/out/raw/<name>.png <W> <H>
  ```

  例：`HN_CLOCK=0 HN_RENDER_SCALE=1 dist/hncore-macos-arm64 render examples/inline-flow.html spikes/parity/out/raw/inline-flow.png 700 340`。
- `dist/hncore-macos-arm64` 是 C99 无头 CLI（`render|parse|layout|paint|text|boxes|verify`），macOS arm64 本机可运行；`hnapp-macos-headless` 不支持 `--help`/未用于本次（`hncore render` 已满足：静态单帧、确定性、1x 离屏）。未改 C99/dist。
- C99 渲染特性（实测）：
  - **外部 CSS**：`hncore` 先找**同名 `<stem>.css`**（`agent-card.html`→`agent-card.css`、`showcase.html`→`showcase.css`，无需 `<link>`）；找到即用；否则取**首个** `<link rel=stylesheet>`（`webpage.css`；`ui-kit.html` 的 href 是 **`.html` 后缀的纯 CSS 片段** `ui-kit-head.html`）；**一次只载一张表**。`<link>` href 相对文档目录（先试 cwd 再拼文档目录）。
  - **`<include src>`**：装载期相对**包含文件目录**展开（`include-demo` 2 层嵌套已验证）。
  - **资源路径**：`<img src>`/CSS 资产先试 cwd，再拼文档目录。因此 `showcase`/`image-lab` 的 `src="examples/assets/..."` 在仓库根运行时可解析；其余示例的 `webpage.css`/`fixtures/...` 相对 `examples/` 解析。
  - **`hx-*`/`sys://`**：`hncore render` 不执行（只有 daemon/rt 执行）；初始态保持占位（如 webpage 的 `…`、message-card 的空 `#live`）。
  - **`<meta name="hn-theme" content="dark|light">`**：`hn_theme.c` 注入整套主题 CSS（`:root/body` 令牌、`html,body` 背景/前景/字号/行高、h1/h2/p/ul/ol/li/a/code/blockquote/hr、`.card` 阴影、input 等）。`ui-kit`、`image-lab` 依赖它（见 `notes-m2-wip.md` A）。
  - **字体**：`hnsoft.c` 用单一 FreeType face（`PingFang.ttc` 优先），**忽略 font-family/weight/italic**（所有文字 PingFang，无粗/斜体合成）；`<pre>`/`monospace` 在 C99 也不是 Menlo。
  - **`HN_CLOCK=0`**：动画/媒体推到 t=0；`HN_RENDER_SCALE=1`：离屏 1x。两次 raw PNG 逐字节一致（10/10）。
- 新引擎的 `--app-root` 按例设置（`manifest.tsv` 的 `app_root`）：
  - `default` → `--app-root examples`（含 CSS/link/include 相对 `examples/` 的例）；
  - `.` → `--app-root .`（`showcase`/`image-lab` 的 `src="examples/assets/..."` 按仓库根）。
  - 建议新引擎/宿主按 C99 口径做路径回退：CSS sidecar 由 `--page` 文档路径推导（与 app-root 解耦），`<link>`/include 按文档目录，asset 先 app-root 再文档目录。
- 新引擎命令（脚本实际执行；报告展示相对路径）：

  ```bash
  HN_CLOCK=0 host/build/hn-host --page examples/<page>.html --app-root <root> \
    --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
    --out spikes/parity/out/<name>.png --width <W> --height <H> --timeout-ms 15000
  ```

## 选例（10 = 8 core + 1 partial + 1 contrast）

清单唯一来源：[`manifest.tsv`](manifest.tsv)（列：`name page width height app_root category region region_label deps features known_gaps`）。

| 示例 | 尺寸 | 类别 | 覆盖的 M2 特性 | 外部依赖/注意 |
|---|---|---|---|---|
| `inline-flow` | 700×340 | core | 行内 `b/i/span/a`、CJK 换行、基线/行高 1.8、行内高亮圆角 | 纯内联 CSS；无外部资源。尺寸取自 `screenshots/inline-flow.png`（1400×680 @2x） |
| `theme` | 760×480 | core | CSS 变量、flex 双栏、渐变按钮、边框/圆角、中文、`@media(max-width:600)` | 内联 CSS；初始尺寸不触发窄屏分支 |
| `message-card` | 330×360 | core | 中文、行内 `b/span`、渐变头像、flex 按钮、圆角/边框、`margin-top:auto` | 内联 CSS；hx/sys 忽略；hover 静态态 |
| `agent-card` | 360×520 | core | 同名 `agent-card.css`、flex、边框/圆角、中文、真实 `<button>` | **无 `<link>`，靠同名 sidecar CSS**；`<button>` UA |
| `webpage` | 520×600 | core | 外链 `webpage.css`、语义标签、`ol/ul`、`inline-flex` chips、`hsl/hex3/rgba/rem/vw`、相邻兄弟 `opacity`、中文 | **`<link>` 外链 CSS**（同名+link 同文件）；hx 占位 `…` |
| `include-demo` | 460×560 | core | 3 条 `<include>` + 2 层嵌套、内联样式、渐变/边框/圆角、中文 | 片段相对文档目录；**本页无图片**（lead 候选描述中的 PNG 实际在 image-lab/showcase） |
| `ui-kit` | 920×900 | core | 外链 `ui-kit-head.html`（纯 CSS 片段）、复杂 flex/inline-block、`<pre>`、进度条/柱图、边框/渐变、`.kbd` box-shadow、中文 | **`<link>` 外链 CSS**；`<meta hn-theme=dark>`；布局面广 |
| `showcase` | 920×620 | core | 同名 `showcase.css`、4 张 PNG 头像、多 stop gradient、4 处 box-shadow、边框/圆角、侧栏/卡片/滚动列表、中文、`<button>` | **同名 sidecar CSS + `examples/assets/...`（`app_root=.`）**；hx 忽略；`.list` 初始顶部 |
| `image-lab` | 920×880 | partial | 8 张 PNG + `object-fit: contain/cover/fill/none`；中文说明 | `app_root=.`；GIF×4、Lottie×2 在 PNG 区域之外（M2 明确不支持）；主判定区域 `0,498,920,326`（③④ 段） |
| `inputs` | 460×420 | contrast | 初始态表单：4 `<input>`（预填/placeholder）+ `<button>` + label/中文 | 表单/IME 不在 M2，仅作对照；尺寸取自 `tools/reshoot_docs.c`（460×420） |

**为什么这样选 / 与 lead 候选的差异**

- 8 个 core 覆盖 M2 的全部目标面：文本/CJK/行内换行（inline-flow、theme、message-card、agent-card、webpage、ui-kit）、外部 CSS 两种口径（同名 vs `<link>`）、PNG + object-fit（showcase、image-lab）、边框/圆角/渐变/阴影/opacity（theme、message-card、agent-card、webpage、ui-kit、showcase）、include（include-demo）。
- **`agent-chat` 未入选**：它依赖 `hn-md` 直染（assistant 消息）+ `hn-stream` 跟随 + 外链 CSS + `<input>`，M2 未覆盖 `hn-md`/`hn-stream`，对等会被直染差异淹没；改用 `showcase`（同样外链 CSS，且同时覆盖 PNG/阴影/多 stop 渐变/中文）。
- **`showcase` 是新增（lead 候选之外）**：M2 的 PNG + box-shadow + 3-stop 渐变 + 同名 CSS 需要真实页面承载；它在这 10 例里是唯一同时含这些的整页 UI。
- `image-lab` 标 partial（PNG 区域主判定）；`inputs` 标 contrast（M2 外）；二者不计入 core 通过率。
- 其它未选：`dashboard`（同名 CSS + hx 骨架，无 PNG/阴影；与 showcase 重复）、`agent-stream`（hn-stream + 外链 CSS）、`md-demo`/`fmt-demo`（hn-md/hn-json 直染）、`overlay`（position fixed/ellipsis）、`transparent`（Lottie/mesh）、`canvas-lab`/`threejs-*`/`lottie*`/`live2d*`/媒体/网络/表单交互例（M2 外）。后续可往 `manifest.tsv` 加行（见下）。
- 尺寸：有 `<meta name="hn-window">` 的用 meta（含 `WxH@x,y` 取 `WxH`）；`inline-flow`（无 meta，700×340）与 `inputs`（无 meta，460×420）用显式表并注明来源。

### 加一个示例

1. 在 `manifest.tsv` 加一行（列顺序见文件头；`region` 可 `-` 或 `x,y,w,h`；`category` 用 `core|partial|contrast`）。
2. `spikes/parity/run_parity.sh --golden-only --only <new>` 生成 golden；确认 `out/raw/<new>.png` 与 C99 命令合理。
3. `spikes/parity/run_parity.sh --compare-only --only <new>` 看 diff；再全量重跑刷新 `REPORT.md`。
4. 若新例依赖新资源根，填 `app_root`（`default` 或 `.`）；若需要按区域判定，填 `region` + `region_label`，并在 `category=partial` 下说明已知不支持区。

## M2 支持 / 不支持矩阵（验收口径）

| 能力 | 本集验收例 | M2 目标 | 备注 / 风险 |
|---|---|---|---|
| 文本 / 中文 / CJK fallback | 全部（重点 inline-flow、theme、message-card、webpage、ui-kit、include-demo） | 支持：host `hn:os/text` + CoreText shaping/raster + 引擎字形缓存 | C99 FreeType 单 PingFang 且忽略 weight/italic；M2 CoreText 排版更正确但字形/断行/行高不同 → 文本页有字体底线差异（见 `notes-m2-wip.md` C） |
| 行内布局 / 自动换行 / 基线 / line-height | inline-flow、message-card、webpage、ui-kit、include-demo、showcase | 支持：IFC、`b/i/span/a`、换行、基线、空白折叠 | 断行点对字体度量敏感；`inline-block`/`inline-flex` 需参与 IFC（见笔记 B） |
| 外部 CSS：同名 sidecar | agent-card、showcase | 支持：`hn:os/app::sidecar_css`（按 `--page` 同名 `.css`） | C99 同名优先于 `<link>`；无 `<link>` 页（agent-card/showcase）只能靠它 |
| 外部 CSS：`<link rel=stylesheet>` | webpage、ui-kit | 支持：文档序加载，CSS 片段可为 `.html` 后缀 | `<link>` 按 app-root/文档目录解析；`ui-kit-head.html` 内容是纯 CSS |
| `<include src>` | include-demo | 已有（Phase 0/1） | 相对包含文件目录；2 层嵌套 |
| PNG 解码 + `object-fit` | image-lab（区域）、showcase（头像） | 支持：PNG（IHDR/RGBA/alpha）、contain/cover/fill/none、固有尺寸 | image-lab 区域主判定；GIF/Lottie 区域外不支持 |
| 边框 / 圆角 | theme、message-card、agent-card、webpage、ui-kit、showcase、include-demo、image-lab | 支持：四边 border（宽度/颜色/圆角裁剪） | 1px 边框/圆角 AA 与 C99 边缘像素差异；border-box 尺寸需对齐 |
| box-shadow | ui-kit（`.kbd`）、showcase（hero/按钮/成员卡/logo 4 处） | 支持：外阴影（`0 dx dy blur rgba`） | 阴影模糊/扩散半径与 C99 实现差异；多阴影/inset 暂未见 |
| 渐变 / background-image / opacity | theme、message-card、include-demo、ui-kit、showcase、webpage（opacity） | 支持：线性渐变（含多 stop）、背景图、opacity | **多 stop**：showcase hero 是 3-stop（当前新引擎只取首尾两色 → 偏差）；`background-image: url()` 本集没用（仅 gradient） |
| CSS 变量 / `@media` / 单位 | theme（变量/媒体查询）、webpage（hsl/rem/vw/opacity）、ui-kit（变量 fallback） | 支持：变量+fallback、媒体查询、常见单位 | `hn-theme` 主题令牌需注入（ui-kit/image-lab 依赖）；初始尺寸不触发 theme 600px 窄屏分支（可另加窄屏变体） |
| 列表 marker / `<pre>` / `<button>` UA | webpage、ui-kit、agent-card、showcase、inputs | 支持：UA 对齐 C99（marker、pre 空白、button 缺省） | `<button>` 需 shrink-to-fit/inline-block；`<pre>` 在 C99 实际走 PingFang（非等宽）；列表 marker 需绘制 |
| `<meta hn-theme>` 主题 | ui-kit、image-lab | 支持：dark/light 令牌 + `html,body` 基础 + 主题 UA 覆盖 | 见 `notes-m2-wip.md` A；当前最大缺口 |
| 表单控件 / IME | inputs（contrast） | **M2 不支持**（M4 表单阶段） | 仅作对照；input 盒/值/placeholder/按钮文本 |
| GIF / Lottie / Canvas / 3D / 媒体 / 网络 | —（image-lab 区域外 GIF/Lottie 仅观察） | **M2 不支持** | `image-lab` 主判定排除；`agent-chat`/md-demo/fmt-demo 的 hn-md/hn-stream 亦不在 M2 |
| hover / transition / animation | 静态初始态 | 不参与静态对等 | 初始态无 hover/focus；`HN_CLOCK=0` 固定；`theme` 的 transition、ui-kit `.dot-run` 动画、message-card hover 不在静态对比内 |

## 风险、限制与已知差异

1. **字体栈不同（最大风险，非 bug）**：C99 `hnsoft` 只用 PingFang.ttc 一个 FreeType face，忽略 `font-family`/`weight`/`italic`；M2 用 CoreText（SF/PingFang/Menlo、粗斜体生效）。结果：文本页即使盒布局一致也会有约 8–20%+ 像素差与断行差异（`theme`/`include-demo` 的 ~8.6% 即字体/AA 底线）。**默认 PASS 2% 对文本页过严**：可调 `--pass-threshold`（如文本页 0.10–0.12）或按例加阈值；后续可补几何/文本 bbox 对照或"字体归一化"对比。当前脚本没有按例阈值（全局可配），需要时可在 manifest 增加或改阈值重跑。
2. **C99 与 M2 的光栅化差异**：AA/圆角/混合/渐变抖动/文本 gamma 舍入不同 → 边缘像素差；`>8` 已过滤部分。SSIM 对深底文字 AA 也敏感。
3. **UA 样式表差异**：C99 UA 与 `engine/style/ua.mbt` 已按注释对齐（h1 32、h2 24、button UA 等），但 `hn-theme` 主题会再覆盖一批（h1 20、h2 16、p/li 颜色、`.card` shadow、input 等）；`button` 的 block/inline 行为（见笔记 B）会直接改变布局。
4. **外部 CSS 路径/顺序**：C99 = 同名优先、首个 `<link>`、仅一张；M2 当前实现 = sidecar + 所有 `<link>` + `<style>` 叠加。本集每例只有一张表，顺序/重复无影响；多 CSS 示例需先统一口径。`showcase` 混用：sidecar 由 `--page` 文档路径推导（`examples/showcase.css`），图片按 `--app-root .`（`examples/assets/...`）——**两者不要互相绑定**；`image-lab` 同理（无 CSS 文件，图按 `app-root .`）。
5. **多 stop 渐变**：showcase hero 为 3-stop；当前新引擎只取首尾两色（`style_adapter.mbt` 的 `paint_bg_gradient`），属已知差异；C99 支持多 stop + 位置百分比。
6. **初始态 / 非确定**：`hx-*`、`sys://` 初始态不执行（C99 render 同口径）；C99 两次 raw PNG 逐字节一致；新引擎 headless 一帧确定性（当前无时间采样）。若 M2 引入动画/时钟，需同样固定并重验 golden/对比。
7. **`<button>`/表单**：C99 原生绘制 input 盒/值/placeholder/button；M2 当前对 button 为块级拉伸、input 未绘制（见 `notes-m2-wip.md`）；`inputs` 只作 contrast。
8. **`showcase` `.list` 滚动容器**：初始态在顶端；C99 按固定高度裁剪；M2 的 flex-grow/overflow 裁剪/行高若不同会出现纵向位移（当前 diff 的一部分）。
9. **像素对比的局限**：只看整页/单区域像素，不做 DOM/box/文本 run 级对照（C99 `boxes`/`text` 可作后续补充）；阈值/SSIM 不能完全区分"布局错"与"字体不同"；`out/*.side.png`/`diff.png` 需要人工看归因。
10. **基线时点**：`baseline-m1.md` 采集于 M2 进行中（用 `/tmp` 重建的 M1 engine + M1 host，因为当时 M2 的 `sidecar_css` 导入与旧 host 不匹配）；之后 `REPORT.md` 已被 lead 重跑为 M2-WIP；`notes-m2-wip.md` 记录当前 WIP 线索，均会随 M2 完成过期。
11. **不改示例/引擎**：本目录只读消费 `examples/` 与 `dist/`；`showcase`/`image-lab` 的 `examples/assets/...` 路径未改，靠 `app_root` 适配；`engine/`、`host/`、`demos/`、`examples/`、`docs/`、C99 均未改（`git status` 可见只有 `spikes/parity/` 为本目录新增）。

## 文件清单

```
spikes/parity/
├── README.md            # 本文件
├── REPORT.md            # 最新运行报告（自动生成）
├── baseline-m1.md       # M1 基线快照 + 差距解读（历史）
├── notes-m2-wip.md      # M2-WIP 观察笔记（临时，非门槛）
├── manifest.tsv         # 10 例清单 + 尺寸/app_root/类别/region/依赖/已知不支持
├── run_parity.sh        # 入口（--golden-only / --compare-only / --only / 阈值 / 路径）
├── parity.py            # golden 生成/重压/复现校验 + 新引擎渲染 + diff/SSIM + 报告
├── .gitignore           # out/、__pycache__
├── golden/              # 10 张 C99 golden + provenance.tsv + SHA256SUMS（保留）
└── out/                 # 新引擎渲染/diff/side/日志/raw（gitignore，可再生）
```

## 后续（M2 完成后 / 后续里程碑）

- lead 完成 M2 后：`spikes/parity/run_parity.sh --compare-only` → 看 `REPORT.md` 与 `out/*.side.png`；如默认阈值对文本页过严，可先 `--pass-threshold 0.10 --partial-threshold 0.20` 看整体，再决定是否按例收敛。
- 可选增强（未做，避免过度设计）：按例阈值/权重、文本 bbox 几何对照、按区域多 region、CI 门禁（FAIL 退出非 0）、`--json` 结果、`showcase`/`theme` 窄屏变体、`agent-chat`（等 hn-md/hn-stream 就绪后加入）。

## M2 最终报告（2026-12-18）

- `REPORT.md`：严格阈值（PASS ≤2% / PARTIAL ≤15%）；当前 0 PASS / 3 PARTIAL（theme、include-demo、agent-card）/ 6 FAIL / 1 UNSUPPORTED（inputs 表单对照）。
- `REPORT-m2-text-aware.md`：文本感知阈值（`--pass-threshold 0.10 --partial-threshold 0.25`，因 C99 与本引擎文本口径不同；见 `docs/phase1-text-layout.md` §5）；当前 2 PASS（theme、include-demo）/ 7 PARTIAL / 1 FAIL（image-lab；inputs 为对照）。
- 10 例全部可渲染；结构/特性核对、差异归因与后续优先级见 `docs/phase1-text-layout.md` §5；`notes-m2-wip.md` 为诊断草稿（主题注入/字体口径等已处理一部分）。
- 重跑：`spikes/parity/run_parity.sh --compare-only [--pass-threshold 0.10 --partial-threshold 0.25]`。
