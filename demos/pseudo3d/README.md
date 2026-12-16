# 伪 3D 组件演示（Phase 0 基线）

- `showcase.html` — 静态展示：2 张 CSS 3D 倾斜卡 + 图像网格 + 立方体场景 + 2D 排版/位图文本。
- `bench.html` — 基准页：`<meta name="hn-bench" content="120">`，引擎先渲染首帧再做 119 帧稳态渲染并输出 `bench: frames=119 total_ms=… avg_ms_x100=…`。
- `assets/` — 由 `tools/gen_assets.py` 生成的 `card/mesh/cube` 的 PNG 预览与 PPM（引擎输入，P6）。
- `screenshots/` — 引擎渲染结果（`showcase.png` / `bench.png`）。
- `tools/gen_assets.py` / `tools/gen_font.py` — 可复现资产生成；字体表输出到 `engine/cmd/engine/bitmap_font.mbt`。

运行（先构建引擎与宿主，见仓库根 `docs/pseudo3d-baseline.md` §5）：

```bash
./host/build/hn-host --page demos/pseudo3d/showcase.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/pseudo3d/screenshots/showcase.png --width 1280 --height 880
```

说明：
- CSS 3D 卡：`.tilt-stage`（perspective）+ `.tilt-card`（rotateY/rotateX/translateZ）由引擎映射到 wasm `render_tilt_card`；卡面图片 `card.ppm` 含中文/大标题（避免 ASCII 位图字体的 CJK 限制）。
- `<hn-mesh>` → `render_image_mesh`；`<hn-scene>` + `<hn-light>` → `render_cube`（子 `<hn-mesh geo="box">` 提供贴图/旋转）。
- DOM 文本用内置 8×12 ASCII 位图字体；中文文本走图片资产；纯 wasm 文本栈/ shaping 为后续项。
- 基准口径与优化路线见 `docs/pseudo3d-baseline.md`；**全页 1280×880 稳态约 31 fps，未达 60 fps**，组件级 640×360 cube 109 fps / mesh 50 fps。
