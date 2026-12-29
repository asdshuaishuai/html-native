# M3 daemon JSON-lines 最小子集（headless 单页）

> 注：本文中的断言计数为 M3 阶段历史记录；当前各套件断言数以 `spikes/verify_all.sh` 实际输出为准。`daemon.py` 已远超 M3 最小子集：inline html、window、update、text/dom/eval、A2UI、persist/restore、resident、applet、token/peer/TLS 鉴权均已支持。

`python3 spikes/daemon/run_e2e.py` → **13/13**：启动 `hn-host --daemon --page examples/hx-test-get.html ...`，stdin/stdout 一行 JSON：

- `{"op":"ping"}` → `{"ok":true,"engine":"moonbit","impl":"moonbit-wasm","w":360,"h":180,"daemon":"m3-subset"}`
- `{"op":"event","kind":"click|move|down|up|scroll","x":..,"y":..}` → `{"ok":true}`（坐标命中；不支持 `target` 按 id）
- `{"op":"shot","path":"out.png"}` → 写当前帧（PNG/PPM）→ `{"ok":true,"path":...,"w":..,"h":..}`
- `{"op":"text","element":"out"}` → `{"ok":true,"text":"..."}`（引擎 `publish_text` 快照；无 element 返回整份 id\ttext 行）
- `{"op":"close"}` → `{"ok":true}` 并退出
- `open/update/list/eval/dom/...` → `{"ok":false,"error":"daemon M3 subset supports only ..."}`（完整 C99 多应用 daemon 协议/Unix socket/CLI 兼容未做）

日志在 stderr，响应在 stdout；`out/` 不入库。与 C99 `tools/hn_daemon.c` 的差异：无 Unix socket、无多应用/`open` 热载、无窗口 spawn、无 `text/dom/eval`；M3 首版只做 agent 驱动的单页事件/截图闭环。

## 多应用 Unix socket 子集（`daemon.py` + `run_multi.py`，21/21）

`python3 spikes/daemon/daemon.py [--socket ~/.html-native/hn-daemon.sock] --app-root examples [--token T] [--same-uid | --peer-uid UID] [--tls-cert CERT --tls-key KEY] [--capsule-key KEY]`：Unix socket JSON-lines 监督进程（socket chmod 0600；多客户端线程 + 锁串行处理；`--same-uid`/`--peer-uid` 做 peer 凭据校验，不匹配直接关闭连接；**TLS 加密 socket**：`--tls-cert/--tls-key` 后每个连接 TLS 握手，`hn_cli.py --tls-ca` 校验证书 / `--tls-insecure` 测试用）；每个 app 一个 `hn-host --daemon --page <path>` 子进程（headless）。`--token`/`HN_DAEMON_TOKEN` 设置后除 `ping` 外所有请求需带 `"token"`，否则 `{"ok":false,"error":"unauthorized"}`；`hn_cli.py --token`/`HN_DAEMON_TOKEN` 自动附带。

- `ping` → `{ok:true,engine:"moonbit",impl:"moonbit-wasm-daemon",surfaces:["headless","window"],apps:N}`
- `open {id,path|html,css?,w,h,app_root?,allow_host?,window?,headless?}` →（`css` 对 inline 写 sidecar；对 path 写 `extra.css` 传 `--extra-css`） headless：spawn `hn-host --daemon` 并 ping 确认 → `{ok:true,id,kind:"headless",w,h,pid}`；`window:1` 或 `headless:0`（C99 兼容）：spawn `hn-host --window`（真 Cocoa 窗）→ `{ok:true,id,kind:"window",w,h,pid}`；inline `html`/`css` 写 `out/apps/<id>.html/.css`
- `event` / `shot` / `text {element}` / `dom` / `stats` / `eval` / `dump` → 透传子进程 stdin JSON-lines 并回包（`event` 支持 `target` id 或 x/y 坐标；`dom` 返回 `{"dom":["tag#id",...]}` 数组，对齐 C99）；**window app 对这些 op 返回 `unsupported for window apps (headless only)`**（同 C99 口径）（`text` 来自 `hn:os/app publish_text` 的 DOM 文本快照；`dom` 来自 `publish_dom` 的 `tag#id` 轮廓）
- `close {id}` → headless 发送 close；window terminate/回收子进程
- `list` → `{ok:true,apps:[{id,kind:"headless",w,h,pid}]}`
- `update {id, html?|path?, css?}` → inline/headless/window 均**重启子进程**（无状态保留）：`html` 写 inline 文件或 `out/apps/update_<id>.html`；`path` 切换源文件；`css` 写同 stem `.css`；→ `{ok:true,reloaded:true,id,pid}`（window 另带 `window:true`）
- `resident {id,file,w,h}` → 启动 headless app 并登记 `out/resident.json`；daemon 重启时自动重开；`close` 同时移除登记；`eval` 仍 unsupported

限制：token 为共享密钥（非 peer 凭据/未加密 socket）；`update` 为重启式（非热重载/状态保留）；无 window spawn/多客户端并发（顺序 accept）；`text/dom/eval` 未做；不是 C99 daemon 的逐字节完整协议。`run_multi.py` 覆盖 ping/open×2/list/event→hx 换入帧变化/event target-id/shot×2/inline html open/update 重启帧变化/text a/c/dom/stats/dump/eval 表达式/不支持 JS/unknown/close/list empty（**28/28**）；`run_resident.py` 覆盖 resident 创建/截图/daemon 重启自动重开/截图/close/清空 + window resident 创建/重启重开/close（**9/9**）；`run_auth.py` 覆盖 token 鉴权（ping 免 token、list/open 无/错 token 拒绝、正确 token open/list/shot/close）+ 双客户端并发（**8/8**）；`run_policy.py` 覆盖 `--sys-policy host` 下 uptime 被拒 + stats `sys_denied>=1`（**3/3**）；`run_c99cli.py` 覆盖 C99 `dist/hn` 二进制对本 daemon 的完整 CLI 流程（隔离 HOME + 默认 socket；ping/open/list/text/event/update/shot/dump/close + `--window`；**15/15**）；`run_applet.py` 覆盖 applet 槽位（空列表→open 带 hn-applet→写槽位（含 appId/lastSeen）→applets 列出→close 后保留→reopen 恢复槽位几何→window applet 槽位→applet-remove→空→未知报错）（**16/16**）；`run_sign.py` 覆盖胶囊签名（sig 存在、验签 restore、篡改拒绝、缺签名拒绝）（**8/8**）；`run_tls.py` 覆盖 TLS socket（明文无响应、`--tls-insecure` ping、`--tls-ca` 校验 ping、open/text/close）（**6/6**）；`run_capsule.py` 覆盖 persist/restore 胶囊（html/css/instructions/kv/capabilities/history/applet 校验、KV/applet 槽位还原、restore 后 text/shot、window 胶囊 restore 为 window）（**23/23**）；`run_peer.py` 覆盖 socket 0600/same-uid 接受/错 uid 拒绝（**3/3**）；`spikes/verify_all.sh` 统一跑全部套件（当前 0 failed）。`run_window.py` 覆盖 `open window:1` 真窗 spawn/list kind window/headless ops 拒绝/inline window update 重启（pid 变化）/外部文件修改 watcher 自动重启（pid 变化）/close（**14/14**）；`run_e2e.py`/`run_multi.py` 增加 stats 校验（**12/12** / **25/25**）。

## Agent CLI 子集（`hn_cli.py` + `run_cli.py`，11/11）

**C99 `dist/hn` 二进制实测可用**（`run_c99cli.py` 15/15：ping/open/list/text/event/update/shot/dump/close + `--window`；daemon 响应为紧凑 JSON 以匹配 C99 CLI 解析）；`spikes/daemon/hn`（C99 风格包装，exec `hn_cli.py`）或 `python3 spikes/daemon/hn_cli.py [--socket PATH] <cmd>`（默认 socket `~/.html-native/hn-daemon.sock`（C99 一致），或 `HN_SOCKET`）：
`ping` / `list` / `open <id> <file> [--w --h --app-root --window --css]`（C99 风格；也支持 `open <file> --id`；`open -` 从 stdin 读 HTML；`--css` 对 path app 写 `out/apps/<id>.extra.css` 并经 host `--extra-css` 追加在 sidecar 之后）/ `event <id> [kind] [--kind K --target T --x --y]` / `shot <id> <path>` / `text <id> [element] [--element E]` / `dom <id>` / `stats <id>` / `eval <id> <js>` / `update <id> <file> [--css <file>]` / `applet-remove <name>` / `persist <id> <path>` / `restore <path>` / `close <id>` / `resident <id> <file>`；输出一行 JSON，`ok:true` 退出 0，否则 1。

不是 C99 `hn` 二进制（命令名/参数为实用子集；无 `--advance`/`--window`/`eval`/`update` 等）。`run_cli.py` 验证：ping/`spikes/daemon/hn` wrapper/C99 风格 open/shot/event/text/dom/dump/applets/--element/--kind --target/update 路径重启/open - stdin HTML/`--css` 额外 CSS（红底像素校验）/close（**24/24**）。
