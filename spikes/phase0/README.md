# spikes/phase0/ — Phase 0 端到端探针

MoonBit wasm guest + `hn:os` ABI 探针，配套 `host/` 宿主与 `docs/phase0-host-spike.md`。

| 文件/目录 | 作用 |
|---|---|
| `cmd/guest/main.mbt` | 主探针：读 page（grow-retry）、读 asset、denied/missing 探针、`log`、`now_ms`、`width/height`、`event.poll`、提交 960×600 渐变+矩形帧（确定性公式与 `verify_png.py` 共享）。 |
| `cmd/bad_frame/main.mbt` | 故意提交非法帧（16×16 视口不符 → -6；`rgba_len` 不符 → -5；0×0 → -5），校验宿主错误码与退出码 3。 |
| `cmd/trap/main.mbt` | 越界写触发 wasm trap，校验宿主 trap 报告 + 退出码 1。 |
| `cmd/wasi_probe/main.mbt` | `println` 探针：证明 MoonBit `--target wasm` 的 `println` 走 `wasi_snapshot_preview1.fd_write`。 |
| `app/` | 测试应用根：`page.html`、`hello.txt`、`sub/nested.txt`。 |
| `verify_png.py` | 校验 PNG/PPM 尺寸、RGBA、全像素是否等于 guest 公式（`--mode guest`）或结构检查（`--mode structure`）。 |
| `verify_e2e.py` | 端到端断言（114 项）：ABI 调用链、fnv 字节一致、路径拒绝、PNG、MoonBit native 宿主一致性、错误路径、engine 占位。 |
| `run_e2e.sh` | 构建 host + guests 后运行 `verify_e2e.py`（`--no-build` 跳过构建）。 |
| `bench.py` / `bench.sh` | 冷启动/RSS/帧传输基准 → `out/bench.json`。 |
| `_build/`、`out/` | 构建/运行产物（gitignore）。 |

```bash
spikes/phase0/build.sh        # moon build --target wasm --release（guest/bad_frame/trap/wasi_probe）
spikes/phase0/run_e2e.sh      # build hosts + guests + 114 checks
spikes/phase0/run_e2e.sh --no-build
spikes/phase0/bench.sh
```

实测结果与结论见 `docs/phase0-host-spike.md`；宿主用法见 `host/README.md`。
