# M4 性能基准：2000 卡

`cards2000.html`（8009 元素 / 2000 卡片，1280×900，`hn-bench=5`）：每卡 3 行文本 + 圆角 + 边框 + 背景；`flex-wrap` 尚未实现，2000 卡在单行 flex 中布局（绘制仍覆盖全部 8009 元素；截图只显示视口内前几列）。

```
./host/build/hn-host --page demos/bench/cards2000.html --app-root demos/bench \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/bench/screenshots/cards2000.png --width 1280 --height 900 --timeout-ms 60000
```
实测（Apple Silicon，release，优化后）：parse ≈10–12 ms；首帧 paint ≈382–386 ms；bench 4 帧稳态 **13.75 ms/帧（≈73 fps，稳态 60fps 达标）**（初版 81.25ms）；无阴影变体 11 ms；host total ≈0.5–0.9 s；RSS ≈102 MB。**冷启动首帧仍不达标**；见 `docs/phase2-performance.md`。
