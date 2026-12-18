# M3 daemon JSON-lines 最小子集（headless 单页）

`python3 spikes/daemon/run_e2e.py` → **9/9**：启动 `hn-host --daemon --page examples/hx-test-get.html ...`，stdin/stdout 一行 JSON：

- `{"op":"ping"}` → `{"ok":true,"engine":"moonbit","impl":"moonbit-wasm","w":360,"h":180,"daemon":"m3-subset"}`
- `{"op":"event","kind":"click|move|down|up|scroll","x":..,"y":..}` → `{"ok":true}`（坐标命中；不支持 `target` 按 id）
- `{"op":"shot","path":"out.png"}` → 写当前帧（PNG/PPM）→ `{"ok":true,"path":...,"w":..,"h":..}`
- `{"op":"close"}` → `{"ok":true}` 并退出
- `open/update/list/text/eval/dom/...` → `{"ok":false,"error":"daemon M3 subset supports only ..."}`（完整 C99 多应用 daemon 协议/Unix socket/CLI 兼容未做）

日志在 stderr，响应在 stdout；`out/` 不入库。与 C99 `tools/hn_daemon.c` 的差异：无 Unix socket、无多应用/`open` 热载、无窗口 spawn、无 `text/dom/eval`；M3 首版只做 agent 驱动的单页事件/截图闭环。
