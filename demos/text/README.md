# M2 文本/布局/PNG 对等样例（新引擎输出）

`demos/text/screenshots/` 是 **M2 新引擎**（CoreText 文本 + IFC + PNG + 主题/box-sizing/阴影等）对 `examples/` 中 9 个无脚本示例的渲染结果：
`inline-flow.png`、`theme.png`、`message-card.png`、`agent-card.png`、`webpage.png`、`include-demo.png`、`ui-kit.png`、`examples-showcase.png`、`image-lab.png`、`inputs.png`（对照；表单控件未实现）。

- C99 golden 与逐例 diff：`spikes/parity/golden/`、`spikes/parity/out/*.side.png`（out/ 不入库）、报告 `spikes/parity/REPORT.md`（严格阈值）/`REPORT-m2-text-aware.md`（文本差异容忍阈值）。
- 复现：`spikes/parity/run_parity.sh --compare-only`（需先构建 engine + host）；单例 `--only agent-card`。
- 说明：C99 用单一 FreeType PingFang、整数 advance、无 shaping/粗斜体；本引擎用 CoreText shaping + 真粗/斜体/等宽，因此文本像素/断行点不同是预期差异；结构、CJK/行内高亮/PNG/主题/边框/阴影已在报告中逐例核对（详见 `docs/phase1-text-layout.md` §5）。
- 旧伪 3D 展示页仍由 `demos/pseudo3d/` 提供（文本已升级为真实字体）。
