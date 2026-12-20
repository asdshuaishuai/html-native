# M4 片段报告：通用 CSS transform 图层（3D/2D）

> 分支 `feat/moonbit-wasm-engine` · 2026-12-19。M4 第二个切片；在 OBJ/geo 场景之外补齐 DOM 元素级变换。

## 1. 已实现
- `paint_node` 在普通元素绘制前检测 `cs.transform` 非空（排除 `hn-mesh`/`hn-scene`；`.tilt-card` 特例在更早分支保持）：
  - `transform_matrix_of`：`translate/X/Y/Z/3d`、`scale/X/Y/Z/3d`、`rotate/X/Y/Z`、`rotate3d(axis,angle)`、`skew/skewX/skewY`、`matrix(a,b,c,d,e,f)`、`matrix3d(16)`、`perspective()`（设置透视距离）；按 CSS 列表左乘组合；`transform-origin`（px/%）按盒尺寸解析；`mat4_skew`/`mat4_from_cols_pub` 在 scene 数学层。
  - `shift_layout_subtree`：遍历元素子树，把 `boxes`/`text_runs`/`inline_boxes` 平移到局部坐标（0,0）并重建 `runs_by_node`/`inline_boxes_by_node`；子节点内容（文本/渐变/边框/阴影/圆角/图片/嵌套元素）在临时 Canvas（b.w×b.h）内用原绘制管线光栅化。
  - `render_css_image_layer`（`engine/scene/css3d.mbt`）：把离屏图层按 `css_layer_matrix`（透视 + 变换 + origin）投影为透视校正四边形合成回主画布；perspective origin 取元素盒中心；`transform_guard` 防止对同一节点递归。
  - 嵌套变换：临时绘制期间子元素若也有 transform 会各自走图层；`use_cache=false` 避免临时画布污染缓存。
- **变换后命中**：`hit_at` 先按逆 DOM 序检查带 `transform` 的元素，用 `css_layer_matrix` + `css_hit_test` 判断点是否落在变换后四边形内；命中返回该元素（其子元素不单独命中）。`demos/css3d/hover.events` 在透视卡片中心移动 → `:hover` 边框变化（截图 `screenshots/demo_hover.png`；与静态图 diff bbox 覆盖第一张卡片）。
- **深度排序（preserve-3d 子元素）**：`paint_child_order` 在父元素 `transform-style: preserve-3d` 时，按子元素变换后中心 `css_depth` 升序（远→近）绘制（无 transform 深度 0）；demo `demos/css3d/depth.html`：`.near` 在 DOM 前、`.far` 在后且 `translateZ(-90px)`，排序后 near 覆盖 far（截图 `screenshots/depth.png`）。
- **父级透视**：CSS `perspective` 属性在父元素上作用于子元素（子元素无自身 `perspective()` 时采用父级距离，消失点=父盒中心）；demo 用 `.wrap { perspective: 700px }` + 卡片 `rotateY(±18°) rotateX(∓6°)`；`hit_at` 采用同一透视参数。
- 验证：`demos/css3d/demo.html`（3 张卡片：rotateY/rotateX + 父级 perspective、translateY+scale、对称 rotateY）；headless 渲染成功（elements=19 paint_ms=33；截图可见透视梯形卡片与文字/渐变/阴影；hover 稳态 ~21ms）。
- 回归：`spikes/window` 146/146 + 114/114；native 103/103；`spikes/parity` 10 例数值与 M2 一致（无 transform 的示例不受影响）。

## 2. 限制（诚实）
- **命中测试**：已接入变换后四边形优先命中；但未命中变换四边形时仍会回退到未变换布局盒的 `hit_test`（变换元素的原矩形边缘仍可能误命中）；变换元素的子元素不单独命中（返回变换元素本身）；`pointer-events`/z-index 仍未处理。
- **深度排序**：仅对 `transform-style: preserve-3d` 父元素的直接子元素按中心 depth 排序；无 z-buffer/平面相交拆分、无嵌套 preserve-3d 层级合成、`backface-visibility` 忽略；非 preserve-3d 仍按 DOM 顺序；命中/悬停不按深度排序（逆 DOM 序）。
- **离屏裁剪**：临时画布大小 = 元素盒，元素溢出（阴影/子元素超出盒）会被裁剪；动画/过渡不自动驱动 transform（静态计算；`@keyframes` 变换未接入图层）；`filter`/`opacity` 仍按元素层处理。
- 性能：每个 transform 元素每帧临时 Canvas + 透视合成；未缓存；大页面需后续缓存/脏区（性能门未过）。
- **transform-origin z**：`TransformOrigin.z`（第三值，px/%）；`css_layer_matrix_z`/`render_css_image_layer_z` 按 origin z 平移；`transform-origin_px` 与命中/深度排序一致使用 oz。
- **嵌套 preserve-3d**：父/子各自离屏图层合成（`demos/css3d/nested.html`：outer rotateY(25°) + inner translateZ(40px) rotateX(30°)；截图 `screenshots/nested.png`）；无跨层 z-buffer/平面相交。
- **backface-visibility**：`hidden` 且变换后法线 z（`m[10]`）< 0 时整棵子树不绘制（`demos/backface.html`：front 可见，rotateY(180/120) 背面隐藏）。
- 未支持：跨层 3D 深度缓冲/平面相交（仅 preserve-3d 子项深度排序）、transform 动画/过渡。

## 3. M4 剩余
- 3D 命中/深度排序/`preserve-3d` 与父级透视传递；性能 60fps；Linux/Windows 宿主；纯 wasm 文本栈；C99 切换门禁/`.hnapp`/签名；M3 剩余见 `docs/phase1-network-agent.md` §5。
