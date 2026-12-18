# M4 CSS 3D 变换演示

`demos/css3d/demo.html`：`.wrap { perspective: 700px }`，三张卡片分别使用 `transform: rotateY(±18deg) rotateX(∓6deg)` 与 `translateY(-14px) scale(1.06)`；文本/渐变/边框/阴影在离屏图层内光栅后经透视四边形合成。截图 `screenshots/demo.png`。

复现：
```
./host/build/hn-host --page demos/css3d/demo.html --app-root demos/css3d \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/css3d/screenshots/demo.png --width 760 --height 460
```
`hover.events`（move 140 185）验证变换后命中：`:hover` 边框变色（`screenshots/demo_hover.png`）。

`depth.html`：`transform-style: preserve-3d` + 子元素 `translateZ(±)` → 远→近排序（near 在 DOM 前但覆盖 far；`screenshots/depth.png`）。

实现见 `engine/cmd/engine/paint.mbt`（`transform_matrix_of`/`shift_layout_subtree`/`render_css_image_layer` 调用）；已知限制见 `docs/phase2-css3d.md`。
