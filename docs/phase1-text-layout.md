# M2 报告：文本栈、行内布局、PNG 与 C99 静态对等

> 分支：`feat/moonbit-wasm-engine` · 日期：2026-12-18 · 对应已批准规划的 M2。
> 新增/主要改动：`engine/text/`（新纯逻辑包）、`engine/layout/{layout,inline,hit}.mbt`、`engine/render/{png,canvas}.mbt`、`engine/cmd/engine/{shaper,theme,main,runtime,paint,style_adapter,io,hn_os}.mbt`、`host/hn_text*`、`host/hn_host.c`、`host/build.sh`、`host/moonbit/*`、`spikes/{parity,png,text?}`、`demos/text/`。
> 状态：**M2 功能完成**；native 89/89；host e2e 146/146；Phase 0 回归 114/114；10 个对等用例全部可渲染、无崩溃；像素级差异已量化（§5）并如实归因。

## 1. 文本栈（host 过渡，保留接口）

- **ABI v0.3**（见 `engine/README.md`）：`hn:os/text available() / shape(...) / raster_glyph(...)`；`hn:os/app sidecar_css(...)`（同名 `<stem>.css`，对齐 C99 `hncore` 口径）。
- **宿主实现**：`host/hn_text_macos.c`（713 行，C + CoreText/CoreGraphics，纯 C 无 .m）+ `hn_text_stub.c`（非 macOS：available=0）。字体匹配：`monospace/ui-monospace → Menlo`、`serif/ui-serif → Times New Roman`、`sans-serif/system-ui/-apple-system/system → PingFang SC`（先 PingFang SC 再系统 UI；与 C99 FreeType 单 face PingFang 的拉丁/中文宽度尽量对齐）、具体 family 名经 postscript/family 验证；weight≥600 → bold trait，italic → italic trait（PingFang 无 italic 时保留 regular）；未知 family → 系统字体。
- **shaping/fallback**：`CTLineCreateWithAttributedString` 自动 fallback；`CTRunGetGlyphs/Positions` + 逐 glyph advance（含 kerning、跨 run 边界）；`cluster` 为 UTF-8 字节偏移；ascent/descent/line_gap 取 CTLine 排版度量。`raster_glyph`：`CTFontGetBoundingRectsForGlyphs` + 8-bit gray `CGBitmapContext`（`kCGImageAlphaOnly`）+ `CTFontDrawGlyphs`；`bearing_y` 上方为正；空格/无轮廓 → 16B 头；`out_cap` 不足在写入前 -2。
- **引擎侧**：`engine/text`（纯逻辑，native 3 tests）解码 shape/raster 输出；`cmd/engine/shaper.mbt` 做 shape/glyph 缓存 + `draw_text_run`（alpha 合成）+ `measure_text_styled`；宿主不可用/失败时回退 8×12 位图。字体表 `font_id` 按 postscript+size+traits 去重。
- **验证**：text-host 探针（/tmp，未入库）覆盖 A/你/你好/中英混排/粗体/斜体/monospace/quoted family/空串/非法参数；真实 engine 用 `inline-flow.html`、`agent-card.html`、`showcase` 等确认 CJK/粗斜体/颜色/换行均走 CoreText（非位图回退）；C 宿主与 MoonBit 宿主输出逐字节一致（修了 build.sh 未跟踪 shim include 的 stale 问题：构建前 touch `host/moonbit/shim.c`）。

## 2. 行内布局（IFC）与布局补齐

- `StyleView` 新增：`inline/font_family/font_weight/font_italic/line_height/text_align/white_space/flex_grow/flex_shrink/flex_basis/inline_block/border_box`；`measure_text` 改为 `(String, StyleView) -> TextMetrics{width,height,ascent,descent}`。
- 输出：`Layout.text_runs : Array[TextRun{node,x,y,baseline,width,height,text}]` 与 `Layout.inline_boxes : Array[InlineBox{node,x,y,w,h}]`。
- `engine/layout/inline.mbt`：
  - 块容器内连续行内内容（文本、`display:inline`、`<br>`、inline replaced）走匿名 IFC；块级/flex 子项保持原逻辑；flex 容器子项块化（`inline/inline-block` 都按 flex item 布局）。
  - token 化：ASCII 空白折叠、拉丁按词、CJK 逐字；`white-space: nowrap/pre/pre-wrap`（pre 保留空格与换行、CRLF 合并；pre-wrap 目前等同 pre）；行首/行尾空格丢弃；空白折叠跨文本/内联边界；超宽词按字符硬断；`text-align: left/center/right`；行高 = max(ceil(font_size*line_height), metrics.height)，混排基线按 max-ascent/max-descent 半行距；`<br>` 语义（尾随不产生空行、空行占高）。
  - 内联元素无 box，按行生成 `InlineBox` 片段（嵌套 inline 各一层；`padding_left/right` 向外扩展片段，**不推进行内文本**——M2 近似）；inline-block/inline-replaced 走 `lay_constrained` 生成原子盒。
  - flex grow（`flex:1` 等）分配剩余主轴空间；`flex_shrink` 尚未参与；flex item 自动高度按 IFC 实际内容高回写；flex 直接文本产出单行 run + 兼容 box。
- `engine/layout/hit.mbt`：纯 inline 元素无 box 时用 `inline_boxes` 片段兜底命中（`:hover`/cursor 可命中 span）。
- 测试：`engine/layout/layout_wbtest.mbt` **23 个用例**（换行/行高/基线、对齐、内联粗细/嵌套片段/padding、换行片段、CJK/拉丁、超宽硬断、nowrap、pre/CRLF、br、空白折叠跨边界、块+IFC 混合、flex 块化/直接文本/换行 auto 高/居中、img atomic、inline-block atomic、行高公式、边界空行等）+ `hit_wbtest` 3 个 → **26/26**。

## 3. PNG 解码（纯 MoonBit）

- `engine/render/png.mbt`：`@render.Image::from_png(bytes) -> Image?`；8-bit RGBA/RGB/灰度/灰度+alpha/调色板、过滤 0–4、tRNS、多 IDAT、每块 CRC32 + zlib Adler32 + 解压长度校验；未知 ancillary 跳过、未知 critical 拒绝；非隔行；Adam7/16-bit/1/2/4-bit 返回 None；单边 ≤8192、扫描线/输出/IDAT 各 ≤64MiB；无 panic。
- 验证：12/12 真实 PNG（avatar-a/k/m/r、chart、shot、showcase-diva/pet、three-checker、trace-chart、trace-shot、2048² miku texture）与 PIL 整图 RGBA FNV-1a 逐字节一致；测试夹具覆盖过滤 0–4、各色彩类型、tRNS、多 IDAT、24 个非法夹具；`moon test --target native ./render` 17/17；`moon test --target wasm ./render` 15/15；`spikes/png/` 夹具/校验脚本/README。
- 性能（native release）：小图 0.6–1.8 ms；2048² ≈71 ms；引擎 `get_image` 缓存 `Image`（每图只解一次）。引擎按魔数选择 `from_png` / `from_ppm`。

## 4. 绘制/样式补齐（M2）

- **主题注入**：`cmd/engine/theme.mbt` 内置 C99 `hn_theme.c` 的 dark/light 令牌/排版 + BASE_CSS，页面 `<meta name="hn-theme">` 时插在 UA 之后、作者样式之前（含 `--bg/--card/--ink/--dim/--line/--accent/--accent-2`、body `font-size:13;line-height:1.55;background:var(--bg)`、h1/h2/p/a/code/blockquote/`.card` 等）。ui-kit 78.6→31.0%，image-lab 78.6→21.7%（去透明底后）。
- **CSS 加载**：`hn:os/app sidecar_css`（同名 CSS）→ `<link rel=stylesheet>`（文档序）→ 内嵌 `<style>` → inline；`compute_page_styles`。
- **box-sizing**：`StyleView.border_box`（默认 content-box，`border-box` 才含 padding；布局结果 + 显式宽高/flex item/absolute 都换算；border 宽度暂不计入内容盒）。showcase（examples）34.3→22.4%。
- **多 stop 线性渐变**：`Canvas::fill_linear_gradient_stops` + 缓存（`paint_bg_stops`）；3-stop hero 渐变修正；2-stop 仍走快速路径。
- **box-shadow**：外阴影 `fill_soft_round_rect`/`fill_round_rect`（spread/offset/柔边；inset 跳过）；**边框**：直角四边 `fill_rect`、圆角 `stroke_round_rect`；**background-image: url()**（按 cover 绘制；background-size 未实现）；**object-fit**：fill/cover/contain/none/scale-down（img 盒内裁剪）；**opacity**：背景/圆角矩形/边框/阴影/文本按元素 computed opacity 应用（不重复乘父级）；**theme/box-sizing/多 stop** 见上。
- **已支持但未完全对齐**：`box-shadow` 模糊为近似；圆角图片/背景图不裁剪；四边不同边框只近似；background-size/position 未支持；多背景层不支持；百分比 width/height 仍多为 auto/忽略（flex/absolute 除外）。

## 5. C99 静态对等（`spikes/parity/`）

- Oracle：`dist/hncore-macos-arm64 render examples/<x>.html out.png W H`（`HN_CLOCK=0 HN_RENDER_SCALE=1`；每例两次逐字节一致）；10 张 golden 在 `spikes/parity/golden/`（含 provenance/SHA256SUMS）。
- 选例（10 = 8 core + partial + contrast）：inline-flow(700×340)、theme(760×480)、message-card(330×360)、agent-card(360×520)、webpage(520×600)、include-demo(460×560)、ui-kit(920×900)、showcase(920×620)，image-lab(920×880，主看 PNG/object-fit 区域 0,498,920,326)，inputs(460×420，对照；表单控件不在 M2)。
- 判定：像素差 >8；默认严格阈值 PASS ≤2% / PARTIAL ≤15%。脚本 `spikes/parity/run_parity.sh [--compare-only|--golden-only|--only ...]`；`--pass-threshold/--partial-threshold/--pixel-threshold` 可调。

| 用例 | 严格结论 | 全页 >8 | SSIM | 文本感知阈值(10%/25%) | 主要差异 |
|---|---|---:|---:|---|---|
| theme | PARTIAL | 6.93% | 0.874 | PASS | 字体栅格化/行高；结构对齐 |
| include-demo | PARTIAL | 8.66% | 0.819 | PASS | 字体栅格化/圆角 AA |
| agent-card | PARTIAL | 14.27% | 0.786 | PARTIAL | 字体宽/行高累积、按钮位置（已修全宽）；卡底 419 vs 432 |
| inline-flow | FAIL | 16.58% | 0.628 | PARTIAL | 字体宽度导致断行点不同；行内结构/高亮正确 |
| webpage | FAIL | 16.84% | 0.738 | PARTIAL | 字体/行高、列表项目符号/页脚 y 偏移（marker 已绘制）；rem/百分比圆角已修 |
| message-card | FAIL | 23.30% | 0.723 | PARTIAL | 字体宽度导致 3 行 vs C99 4 行；按钮行 y 偏移 |
| showcase | FAIL | 22.26% | 0.793 | PARTIAL | 字体/行高、box-shadow/圆角、头像/卡片位置；渐变/box-sizing 已修 |
| image-lab | FAIL | 21.63%（区域 31.28%） | 0.663 | FAIL | GIF×4/Lottie×2 不支持（§①②）；PNG/object-fit 已绘制；③④ 布局/字体差异 |
| ui-kit | FAIL | 22.64% | 0.643 | PARTIAL | 复杂 flex 比例/`pre`/inline-block/阴影；主题/百分比圆角已修；待继续 |
| inputs | UNSUPPORTED | 24.86% | 0.825 | PARTIAL | 表单控件/值/placeholder 未绘制（M2 外） |

- 严格报告：`spikes/parity/REPORT.md`；文本感知阈值报告：`spikes/parity/REPORT-m2-text-aware.md`；M1 基线：`baseline-m1.md`；根因线索：`notes-m2-wip.md`。
- 严格阈值最终：0 PASS / 3 PARTIAL（theme、include-demo、agent-card）/ 6 FAIL / 1 UNSUPPORTED；文本感知阈值：2 PASS / 7 PARTIAL / 1 FAIL（image-lab，区域 31.28% > 25%）。相对 M2 初版：ui-kit 30.98→22.64%、webpage 17.82→16.84%、inline-flow 16.95→16.58%、showcase 22.41→22.26%（主题注入、box-sizing、多 stop 渐变、百分比圆角、intrinsic 行内宽度、font-size 取整、CJK 前空格修复等）。
- **核心结论**：10 例全部可渲染（无 ERROR/崩溃）；CJK/粗体/斜体/行内换行/颜色/高亮、PNG、阴影/边框/渐变/圆角/background、主题、同名+外链 CSS 均正确；像素差异主要来自 **文本栅格化与字体度量口径**：C99 用单一 FreeType PingFang face、整数 advance、无 shaping/kerning、无真实粗/斜体、monospace 也非等宽；M2 用 CoreText shaping/kerning + 真实粗斜体/等宽 → 字宽/断行点/基线略异。结构类残留：marker、部分 flex 比例、pre/inline-block 边角、阴影近似、GIF/Lottie/表单不支持。详见 `REPORT-m2-text-aware.md` 与逐例自定义。**不建议为像素级对齐而退回 C99 的文本口径**；M3/M4 可加「兼容字体度量模式」或对等以结构/几何为准。

## 6. 测试与性能

| 项目 | 结果 |
|---|---|
| `cd engine && moon test --target native` | **89 passed / 0 failed**（parser 33 + render 17 + scene 10 + layout 26 + text 3） |
| `spikes/window/run_e2e.sh --no-build` | **146 passed / 0 failed**（含 cocoa_probe 61/61、旧 guest） |
| `spikes/phase0/run_e2e.sh --no-build` | **114 passed / 0 failed**（C 宿主与 MoonBit 宿主 engine PNG 逐字节一致，已修 stale shim） |
| `moon build --target wasm --release` | 通过（engine.wasm ≈ 488 KB；host 22.68 MB / MB host 22.77 MB） |
| showcase one-shot paint（1280×880，warm） | ~106 ms（含 3 份 PPM 解码 + 文本/字形栅格化；首轮冷启动可 300ms+） |
| inline-flow paint（700×340） | 19–20 ms |
| agent-card paint（360×520） | 17 ms |
| hover 稳态（showcase `--events`） | ~45 ms/帧（M1 33–45；文本 shaping 缓存命中，主要仍为卡片重渲染 + 合成） |
| bench 动画（1280×880，cache off） | 30.5 ms/帧（≈33 fps） |
| PNG | 12/12 资产逐字节一致；release 小图 0.6–1.8ms、2048² 71ms（native，缓存前） |

## 7. 已知缺口 / 下一步

- **文本**：BiDi/竖排/复杂脚本、font-weight 300 不变细、PingFang italic 缺失、无 letter-spacing/word-spacing 应用、无 text-decoration/text-shadow、无行内元素上下 padding/margin、inline padding 仅片段近似、pre-wrap 不换行、white-space pre-line 未区分。
- **布局**：flex shrink 未实现、flex-wrap/align-content/align-self/基线对齐未实现、百分比宽高/最小最大尺寸多数忽略、border 宽度不计入 content-box、table/grid/list marker 未实现；inline-block 嵌套/绝对定位边界待补。
- **绘制**：box-shadow 近似、多背景层/background-size/position、radial-gradient、filter、text-overflow/line-clamp、圆角裁剪图片；`<button>`/`<input>` 表单控件未绘制（M3/M4）。
- **CSS/HTML**：见 `engine/PARSER.md` §7（calc()/多背景/伪元素/`:has`/链接与 style 严格交错序等）；外链 CSS 统一置前（不保留 link/style 文档交错）。
- **对等**：C99 文本口径差异是当前像素差主因；如需结构级 PASS，建议 parity 增加「几何/文本行数/颜色区域」指标或兼容文本模式（M3 讨论）；当前保留严格与文本感知两份报告。
- **下一步（M3）**：`hn:os/net` + HTTP/1.1 + `hx-*` + 能力宿主/权限 + daemon/CLI 兼容；表单/IME 与富媒体（GIF/Lottie）按 v0.5 排期。
