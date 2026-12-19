# M4 性能基线（2026-12-19）

> 目标（计划）：2000 卡 parse/layout/paint、hover/动画 60fps、空闲 CPU、内存。本文件只记录**实测**与差距，不声称达标。

## 实测
| 场景 | 元素 | parse | 首帧 paint | 稳态 | 备注 |
|---|---:|---:|---:|---:|---|
| `demos/bench/cards2000.html`（1280×900，`hn-bench=5`，cache off） | 8009 | 9–12 ms | **300 ms**（StyleView+IFC 缓存 + 测量缓存 + 短 ASCII per-char 测量 + 宿主 fast path；此前 382–386） | **13.25 ms/帧（≈75 fps，稳态 60fps 达标）**（初版 81.25ms） | flex-wrap 未实现（单行 flex）；2000 卡 × 3 行文本（约 6000 text runs）；卡 `overflow:hidden` 使离屏子树可裁剪；无阴影变体 11 ms/帧；host total ≈0.5–0.9 s，RSS ≈102 MB |
| `demos/pseudo3d/showcase.html`（1280×880） | 59 | ~0 | ~106 ms（warm；首轮冷启动可 300ms+） | hover 稳态 ~45 ms/帧；bench 动画 30.5 ms/帧（M2） | 文本 shaping 缓存命中；卡片组件缓存 |
| `demos/css3d/demo.html`（760×460） | 19 | 3 ms | 33 ms | hover ~21 ms（events 稳态） | 3 张 transform 图层每帧离屏 + 透视合成（父级 perspective） |
| `examples/inline-flow.html` | 19 | 0 | 19–20 ms | — | 文本/行内 |
| `examples/agent-card.html` | 33 | 0 | 17 ms | — | — |

## 已做优化（本轮）
- **视口裁剪**：① 文本 run 完全在 canvas clip 外时跳过 shape 查找/逐 glyph 合成；② `runs_by_node`/`inline_boxes_by_node` 只收视口内 run；③ `overflow:hidden|clip` 且非 absolute/fixed、无 transform 的元素，若「盒 + 外阴影扩展」完全在 clip 外则整棵跳过（阴影范围并入包围盒，避免漏画进入视口的阴影）。
- **宿主短 ASCII fast path**（`host/hn_text_macos.c`：≤12 字节可打印 ASCII 且字形齐全时用 `CTFontGetGlyphsForCharacters`+`CTFontGetAdvancesForGlyphs` 直接输出，省去 CTLine/attributed-string；缺字形回退完整 CTLine）：首帧 372→348 ms（后续布局缓存后 328ms）；对等 10 例数值不变（image-lab 区域 31.28→31.29% 舍入），hx 29/29、e2e 146/114 全绿。仅短 ASCII token 走 fast path，无 kerning；长串/CJK/复杂脚本仍完整 shaping。
- **布局期文本测量缓存**（`engine/layout/inline.mbt`：`measure_cache`，key=text+font_size/weight/italic/family）：重复段落/标签在布局期只测一次；首帧 382–386→372 ms（重复文本变体 260→250ms），稳态 12.75–13.75ms/帧。剩余冷启动主因仍是 4000+ 唯一字符串的宿主 shape（~120ms）与 8000 元素 style/layout（~68ms 无文本基线）。
- **跳过 body 重复整屏背景**：`paint_document` 已用 `canvas.clear(body_bg)` 清屏，若 body 是纯色不透明（无渐变/图片/圆角/透明度）则 `paint_node` 不再重复整屏填充（`skip_body_bg`）。
- 效果：2000 卡稳态 **81.25 → 19.25 → 13.75 ms/帧（≈73 fps，稳态 60fps 达标）**；无阴影变体 11ms；5 卡 8ms；首帧 453→382–386 ms（冷启动/首帧仍不达标）。对普通页面无回归（`spikes/parity` 10 例数值不变；`spikes/window` 146/114 全绿；native 103/103）。

## 冷启动首帧分解（`hn-bench` 时引擎日志 `perf: style_ms=… layout_ms=… paint_ms=…`）
- 2000 卡（8009 元素）：**style 67ms / layout 218ms / paint 15ms**（首帧合计 ~300ms；缓存前 layout 272）。
- 同页重复文本变体：style 67 / layout 129 / paint 13（IFC 缓存前 171；唯一字符串 shape 贡献 ~100ms）。
- 无文本变体（2011 元素）：style 44 / layout 4 / paint 12 → 文本节点布局（6000 个 text node 的 IFC/token/measure）是首帧主因（~268ms），其中重复文本布局 ~171ms、唯一字符串宿主 shape ~100ms。
- 短 ASCII（≤12 字节）**按字符测量**：宿主 fast path 本就逐字符 advance 求和（无 kerning），`measure_text_styled` 改为按字符调用 `shape_host_text`（字符级缓存）再求和 → 唯一 token 的宿主 shape 调用从 4000+ 降到 ~70；layout 248→218ms、首帧 328→300ms；对等 10 例数值不变（hx 37/37、native 110）。
- 已做：布局期 StyleView 缓存（`compute_and_paint`，避免重复长度换算）→ layout 272→259ms；单文本节点 IFC 结果缓存（`inline.mbt` `ifc_cache`，key=text+样式+cw；重复文本 layout 171→129ms）→ 2000 卡 layout 248ms、首帧 328ms。测试仍 26/26。
- 优化候选：单行短文本整串 fast path（需处理 token run 语义/测试；试做仅省 6ms 已回退）、布局阶段延迟/批量 shape、更细粒度 IFC 缓存；`perf_log` 仅在 `hn-bench>1` 时打印。

## 与 60fps 的差距 / 归因（待做）
- **稳态**：2000 卡 13.75ms/帧（73fps）达标；5 卡 8ms 说明固定成本主要是整屏 clear + 可见卡绘制。
- **冷启动首帧**：parse 10–12ms + style/layout/text shape ≈300ms（style 67 / layout 218 / paint 15），仍远高于 16.7ms；需缓存/并行/增量布局或预热；交互首帧同口径。
- 2000 卡稳态仍每帧遍历/判定 2000 卡 + 过滤 6000 run；无脏区/组件层缓存；文本逐 glyph 合成；flex-wrap 未实现导致布局宽度异常（不影响元素数）。
- 优化候选：① 文本 run/段落缓存（按 node+text+style+baseline 缓存已光栅字形/位图）；② 组件/卡片层缓存 + 脏区重绘（hover 只重绘受影响卡片）；③ 圆角/阴影/边框 SDF 批处理或快速路径；④ flex-wrap；⑤ transform 图层缓存/变换矩阵动画；⑥ 减少每帧样式/布局重算/run map 构建（可按 layout 版本缓存 runs_by_node）；⑦ 跳过离屏但 overflow 可见的子树需处理子元素/阴影溢出。
- 自动阈值：`demos/bench/run_bench.sh`（稳态 ≤16.67ms；冷启动报告；`--strict` 16.7ms 仅作跟踪）+ `demos/bench/run_typical.sh`（典型页 inline-flow 首帧 ≤25ms）；默认 wasm 文本 + 2 子行定点扫描线光栅后：**稳态 12.0ms/帧（PASS）**、**压力 bench 冷启动 249ms（≤300ms 通过）**、**典型页首帧 19ms（≤25ms 通过）**；完整交接见 `docs/phase2-handoff.md`；后续在 `spikes/bench` 或 CI 中加阈值。

## 说明
- 数字为单机单次采样，未做统计分布；RSS 含 host+wasm 常驻；bench 口径 `use_cache=false`（与 headless 静态一致），交互路径有组件缓存（hover 45ms 仍受全量绘制影响）。
- 本文件随优化更新；当前状态：**性能门未过**。
