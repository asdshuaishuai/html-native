# M4 性能基线（2026-12-19）

> 目标（计划）：2000 卡 parse/layout/paint、hover/动画 60fps、空闲 CPU、内存。本文件只记录**实测**与差距，不声称达标。

## 实测
| 场景 | 元素 | parse | 首帧 paint | 稳态 | 备注 |
|---|---:|---:|---:|---:|---|
| `demos/bench/cards2000.html`（1280×900，`hn-bench=5`，cache off） | 8009 | 10–12 ms | 453–459 ms | **81.25 ms/帧（≈12 fps）** | flex-wrap 未实现（单行 flex）；2000 卡 × 3 行文本（约 6000 text runs）；host total ≈0.83 s，RSS ≈101 MB |
| `demos/pseudo3d/showcase.html`（1280×880） | 59 | ~0 | ~106 ms（warm；首轮冷启动可 300ms+） | hover 稳态 ~45 ms/帧；bench 动画 30.5 ms/帧（M2） | 文本 shaping 缓存命中；卡片组件缓存 |
| `demos/css3d/demo.html`（760×460） | 19 | 3 ms | 23 ms | hover 12 ms（events 稳态） | 3 张 transform 图层每帧离屏 + 透视合成 |
| `examples/inline-flow.html` | 19 | 0 | 19–20 ms | — | 文本/行内 |
| `examples/agent-card.html` | 33 | 0 | 17 ms | — | — |

## 与 60fps 的差距 / 归因（待做）
- 2000 卡 81ms/帧：每帧全量绘制 8009 元素（背景/圆角/边框/阴影 + 约 6000 text runs），无脏区/图层缓存；文本逐 glyph 合成；flex-wrap 未实现导致布局宽度异常（不影响元素数）。
- 优化候选：① 文本 run/段落缓存（按 node+text+style+baseline 缓存已光栅字形/位图）；② 组件/卡片层缓存 + 脏区重绘（hover 只重绘受影响卡片）；③ 圆角/阴影/边框 SDF 批处理或快速路径；④ flex-wrap；⑤ transform 图层缓存/变换矩阵动画；⑥ 减少每帧样式/布局重算（当前交互帧有缓存但仍有开销）。
- 60fps 门尚未设置自动断言；后续在 `spikes/bench` 或 CI 中加阈值。

## 说明
- 数字为单机单次采样，未做统计分布；RSS 含 host+wasm 常驻；bench 口径 `use_cache=false`（与 headless 静态一致），交互路径有组件缓存（hover 45ms 仍受全量绘制影响）。
- 本文件随优化更新；当前状态：**性能门未过**。
