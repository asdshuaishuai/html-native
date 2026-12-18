# M3 `hx-*` / sys:// / 本地 HTTP e2e

`bash spikes/hx/run_e2e.sh [--no-build]`（需 `host/build/hn-host` + engine wasm；脚本会启动 `spikes/hx/server.py 18080`）：

- `hx-test-get`：点击 `#go` → `hx-get="sys://host"` → `#out` innerHTML 换入主机名（不再占位）。
- `hx-test-load`：装载自动 `sys://uptime`，load 只执行一次。
- `hx-test-post`：点击保存 → 表单 `value=hello-hx` POST 到 `sys://store/set?key=note` → `#out` 回显；读回 `store/get`。
- `hx-test-swap`：innerHTML/append/prepend/outerHTML 四种 swap 语义。
- `hx-test-every`：`hx-trigger="every 1s"`，`--events` 的 `wait 1400` 驱动轮询。
- `hx-test-external`：`ftp://` 确定性拒绝，占位保持。
- 本地 HTTP 重定向（`http-redirect.html`）：`/redirect` 302 → `/get?from=redir`，最多 3 跳。
- 本地 HTTP（`spikes/hx/http.html`，18080）：`--allow-host 127.0.0.1,localhost` 下 GET/POST 成功、load 只发 2 请求（GET+POST）；无 allowlist 时 host 拒绝（-3）；`http-manifest.html` 带 `hn-net=example.com` 时引擎侧拒绝 127.0.0.1。

日志在 `spikes/hx/out/*.log`，截图 `spikes/hx/out/*.png`（out/ 不入库）。覆盖含 body margin、load 单次、form 顺序/checkbox-on 等（native net 8 + hx 6 tests）。坐标依赖 body margin/布局；若改布局需同步 `run_e2e.sh` 里的点击点。
