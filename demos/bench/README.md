# M4 性能基准：2000 卡

`cards2000.html`（8009 元素 / 2000 卡片，1280×900，`hn-bench=5`）：每卡 3 行文本 + 圆角 + 边框 + 背景；`flex-wrap` 尚未实现，2000 卡在单行 flex 中布局（绘制仍覆盖全部 8009 元素；截图只显示视口内前几列）。

```
./host/build/hn-host --page demos/bench/cards2000.html --app-root demos/bench \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/bench/screenshots/cards2000.png --width 1280 --height 900 --timeout-ms 60000
```
实测（Apple Silicon，release，优化后）：parse ≈10–12 ms；首帧 paint ≈382–386 ms；bench 4 帧稳态 **13.75 ms/帧（≈73 fps，稳态 60fps 达标）**（初版 81.25ms）；无阴影变体 11 ms；host total ≈0.5–0.9 s；RSS ≈102 MB。**冷启动首帧仍不达标**；见 `docs/phase2-performance.md`。


## 自动阈值（`run_bench.sh`）

`bash demos/bench/run_bench.sh`：跑 `cards2000.html`（1280×900，`hn-bench=5`；`.grid` 为 `flex-wrap: nowrap` 单行压力，保证可见卡数量稳定；flex-wrap 另有 layout 测试），解析 `avg_ms_x100` 与 `paint_ms`；**稳态门 ≤16.67ms/帧**（`BENCH_STEADY_LIMIT_X100` 可覆盖，默认 1667；当前 ~10–14ms PASS）；冷启动仅报告（当前 ~300–382ms，目标 ≤16.7ms 未达标）；`--strict` 同时要求冷启动 ≤16.7ms（当前 FAIL，用于跟踪）。已纳入 `spikes/verify_all.sh`（非 strict）。

## 典型页冷启动与全帧门限（env 覆盖）

- `run_bench.sh`：2000 卡稳态纯 paint 均值 ≤16.67ms/帧（`BENCH_STEADY_LIMIT_X100` 可覆盖，默认 1667）；CI runner 设为 4000（40ms/帧；实测偶发 26ms 尖峰，硬门仍是 fullframe P95≤80ms）。
- `run_typical.sh`：典型页 `examples/inline-flow.html` 首帧 paint ≤25ms（`TYPICAL_PAINT_LIMIT_MS` 可覆盖，默认 25）；已纳入 `verify_all.sh` 与 `switch_gate.sh`。
- `run_fullframe_bench.sh`：2000 卡交互全帧（style+layout+paint+present）P95 ≤25ms（`FULLFRAME_P95_LIMIT_MS` 可覆盖，默认 25）。
- 本地默认值保持严格；GitHub Actions 的 macOS runner 较慢，工作流在 job 级把两者放宽到 80ms，其余门禁不变。
