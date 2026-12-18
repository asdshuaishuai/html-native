# M3 daemon JSON-lines 最小子集（headless 单页）

`python3 spikes/daemon/run_e2e.py` → **9/9**：启动 `hn-host --daemon --page examples/hx-test-get.html ...`，stdin/stdout 一行 JSON：

- `{"op":"ping"}` → `{"ok":true,"engine":"moonbit","impl":"moonbit-wasm","w":360,"h":180,"daemon":"m3-subset"}`
- `{"op":"event","kind":"click|move|down|up|scroll","x":..,"y":..}` → `{"ok":true}`（坐标命中；不支持 `target` 按 id）
- `{"op":"shot","path":"out.png"}` → 写当前帧（PNG/PPM）→ `{"ok":true,"path":...,"w":..,"h":..}`
- `{"op":"close"}` → `{"ok":true}` 并退出
- `open/update/list/text/eval/dom/...` → `{"ok":false,"error":"daemon M3 subset supports only ..."}`（完整 C99 多应用 daemon 协议/Unix socket/CLI 兼容未做）

日志在 stderr，响应在 stdout；`out/` 不入库。与 C99 `tools/hn_daemon.c` 的差异：无 Unix socket、无多应用/`open` 热载、无窗口 spawn、无 `text/dom/eval`；M3 首版只做 agent 驱动的单页事件/截图闭环。

## 多应用 Unix socket 子集（`daemon.py` + `run_multi.py`，15/15）

`python3 spikes/daemon/daemon.py --socket spikes/daemon/out/hn-m3.sock --app-root examples`：Unix socket JSON-lines 监督进程；每个 app 一个 `hn-host --daemon --page <path>` 子进程（headless）。

- `ping` → `{ok:true,engine:"moonbit",impl:"moonbit-wasm-daemon",surfaces:["headless"],apps:N}`
- `open {id,path,w,h,app_root?,allow_host?}` → spawn 子进程并 ping 确认 → `{ok:true,id,kind:"headless",w,h,pid}`（**仅 path**；inline `html`/`window` 不支持）
- `event` / `shot` → 透传子进程 stdin JSON-lines 并回包
- `close {id}` → 发送 close、回收子进程
- `list` → `{ok:true,apps:[{id,kind:"headless",w,h,pid}]}`
- `text/eval/dom/update/resident` → `{ok:false,error:"op ... unsupported in M3 daemon subset"}`

限制：无 peer 鉴权（本地测试/agent 用）；无 inline html/update/window spawn/多客户端并发（顺序 accept）；`text/dom/eval` 未做；不是 C99 daemon 的逐字节完整协议。`run_multi.py` 覆盖 ping/open×2/list/event→hx 换入帧变化/shot×2/unsupported/unknown/close/list empty（**15/15**）。
