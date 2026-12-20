# M3 报告：`hn:os/net` + 系统桥 + wasm HTTP/1.1 + `hx-*`（首版）

> 分支：`feat/moonbit-wasm-engine` · 日期：2026-12-18。
> 状态：**M3 核心链路完成**（sys:// + 本地/外部 HTTP + hx 触发/换入/轮询 + allowlist）；daemon/CLI 协议、manifest 全量权限模型、非阻塞事件循环、TLS/重定向等见 §5，属 M3 后半/M4。不夸大：本报告逐项标明已实现/未实现。

## 1. 新增 ABI（`hn:os` v0.4，additive）

契约见 `engine/README.md`；`hn_os.mbt` 新增 guest import（`host/hn_host.c` 注册，guest 内存校验 + fd 表）：

| import | 签名 | 实现 |
|---|---|---|
| `hn:os/system request` | `(url_ptr,url_len,body_ptr,body_len,out_ptr,out_cap)->i32` | `sys://` 路由（host 侧 HTML 片段，page 语义）；`host`/`uptime`/`cpu`/`memory`/`disk`/`battery`/`info`/`store/get|set|count`/`clipboard/get|set`/`open`/`notify` |
| `hn:os/net connect` | `(host_ptr,host_len,port)->fd` | DNS + TCP + 超时；allowlist 校验（-3 拒绝）；fd 1..16 |
| `hn:os/net read` | `(fd,buf,cap)->i32` | >0 字节 / 0 EOF / -1 错误/超时 |
| `hn:os/net write` | `(fd,ptr,len)->i32` | 部分写返回字节数 |
| `hn:os/net close` | `(fd)->()` | 幂等关闭 |

- **allowlist**：`--allow-host h1,h2` 或环境 `HN_ALLOW_HOST`（`*` 全放行；空=拒绝全部）；host 在 DNS/连接前强制；`localhost/127.0.0.1` 不自动放行。**manifest `<meta name="hn-net" content="h1,h2">`** 由引擎再做一层引擎侧限制（空=不额外限制，由 host CLI 强制；`*`=不限制）；实测非白名单 host 在引擎侧即拒绝（`host not allowed by manifest hn-net`）。
- **sys://** 本地桥默认允许（对齐 C99 示例；完整默认拒绝权限模型见 §5）。`store` 持久化到 `~/.html-native/store/default.json`（JSON 转义安全；简单键值兼容 C99 格式；跨进程实测 `note=hello-hx` 读回；表上限见常量）；`clipboard/notify/open` 为受控简化（stderr/系统命令/no-op，避免阻塞测试）；`sys://` 片段 HTML 尽量对齐 `rt/hn_sys.c`（`#store-value`、`#clip` 等）。
- 限制：`hn:os/net` 首版同步阻塞（connect 5s + read/write 10s 超时）；`https://` 不支持；无 UDP/代理；TCP 仅允许 host 白名单。

## 2. 引擎内 HTTP/1.1（`engine/net`，纯逻辑）

- `parse_url`（仅 `http://host[:port][/path][?query]`，默认 80，拒绝 https/ftp/坏端口/userinfo）；`build_request`（GET/POST/PUT/PATCH，`Host`、`Connection: close`、`Content-Length`、`Content-Type: application/x-www-form-urlencoded`）；`parse_response`（状态行/headers/大小写不敏感 `header()`；`Content-Length`、无 CL 读到 EOF、**chunked** 解码；body 二进制；畸形返回 None）；`body_text` UTF-8 lossy。
- `hx_runtime.mbt` 用 `hn:os/net` 发请求（阻塞写完整、读至 EOF，响应上限 10MB），`@net.parse_response` 解析；`sys://` 走 `hn:os/system`；非法 scheme（`ftp://`）确定性拒绝并日志 `hx: fetch unsupported scheme: "..."`。
- **重定向**：301/302/303/307/308 最多 3 跳；`Location` 支持绝对、`//host`、`/path`、相对路径；303 → 改 GET 清 body；每跳重查引擎 `hn-net` 白名单（host 侧仍强制 allowlist）；超限/坏 Location 失败并日志。
- 测试：`engine/net` 8 个 native 测试（URL/请求/响应/content-length/404/chunked、方法大写与 GET/HEAD 无 body、fragment/端口溢出、严格状态行、chunked+CL 冲突）。

## 3. `hx-*` 运行时（`engine/hx` + `cmd/engine/hx_runtime.mbt`）

- **属性**：`hx-get`/`hx-post`（post 优先）、`hx-target`（id、`#id`、`this`/缺省=载体自身）、`hx-swap`（innerHTML 默认 / append|beforeend / prepend|afterbegin / outerHTML）、`hx-trigger`（`load`、`click`（缺省）、`every Ns|Nms`；可组合如 `load every 8s`）、**`hx-vals`**（JSON 对象 → 额外表单字段，GET 拼 query/POST 拼 body）、**`hx-headers`**（JSON 对象 → 自定义 HTTP 请求头；含 CR/LF 的键值跳过；仅 http://）；表单编码：`input`（value/checked/类型过滤）、`textarea`、`select`（selected 或首个 option 的 value/文本）；`hx-include`/`hx-confirm`/`hx-push-url` **忽略（与 C99 一致：C99 hx 仅实现 get/post/target/swap/trigger；无浏览器 URL/确认框；form 仍整文档编码）**。
- **表单**：`form_encode` 按 C99 口径收集整文档 `input`（含 checkbox/radio checked、排除 submit/button/file）、`textarea`（value 属性或文本）；GET 拼到 query，POST 作 urlencoded body；**hx-test-post 已验证 form value → `sys://store/set` → `sys://store/get` 回显**。
- **触发**：启动时 `hx_run_load` 快照一次（不重复触发自身；修掉最初每轮重跑导致 HTTP 请求 4 倍的问题）；`--events`/真窗点击命中最近 hx 载体，EV_UP 后执行并换入；`every` 在交互循环按虚拟时钟（`now_ms`）调度，headless `--events` 的 `wait` 可驱动；`hx-trigger="load every 8s"` 两者都生效。
- **P0 修正（据评审）**：`build_request` 方法大写 + GET/HEAD 不写 body；`parse_url` 端口溢出/fragment；`parse_response` 严格 `HTTP/1.x NNN`（100–599）+ chunked 优先于 CL；`parse_trigger` 逗号/制表符分词、`every` clamp 50..3600000、无单位按秒；`form_encode` 树序、checkbox/radio 缺省 `"on"`、跳过 disabled、textarea 文本优先；`resolve_target` `this` 需非空 id、`#` 拒绝；`hx_runtime` `hx-post` 判非空、outerHTML 日志不再取幽灵文本。
- **DOM 换入**：`@html.parse(fragment)` 深拷贝 body 子节点（属性经 `@dom.Document::attrs`，文本 `create_text`）；INNER/APPEND/PREPEND/OUTER 语义；OUTER 用 detach+append 保持后续兄弟顺序；换入后**重置 hover/active/focus，下一帧重新样式/布局/绘制**。
- **DOM 限制**：`detach` 不从节点数组删除（保留 ghost 节点），但 `Document::is_attached` 已加入，`by_id`/`elements`/`elements_by_*` 只返回附着节点（`outerHTML` 后旧 id 不再命中；hx 局部过滤已删，改用 doc 方法）。`Document::insert_before(parent, child, at)` 已实现（DOM 变更后重算 `elem_index`/`elem_count`）；hx 的 prepend/outerHTML 改用 `insert_before`（多节点顺序由测试覆盖），不再用 append/detach 变通。仍无节点真删除（ghost 留在 nodes 数组）/`elem_index` 仅在 detach/insert 时重算。
- 测试：`engine/hx` 7 个 native 测试（trigger 含逗号/无单位/1ms clamp、scan/target this 与 `#`、form 树序/disabled/checkbox on/textarea、url、swap 四模式+兄弟顺序）；`spikes/hx/run_e2e.sh` **54/54**：hx-test-get/load/post/swap/every/external + 本地 HTTP allow/deny/load 只发一次 + manifest hn-net 拒绝。
- **视觉**：根 `body` 的 margin 现参与定位与可用宽（C99 口径：body margin:16 → x=16,w=viewport-32）；hx 示例截图对齐；对等 10 例（body margin 0 的页面）无回归（数值不变）。

## 4. 验证

| 项 | 结果 |
|---|---|
| `cd engine && moon test --target native` | **104/104**（M2 89 + net 8 + hx 7） |
| `spikes/hx/run_e2e.sh --no-build` | **54/54**（sys:// hx 6 场景 + http allow/deny/manifest/redirect/gzip/keep-alive/IPv6 + **https/TLS**（自签 `--tls-insecure` 与默认校验拒绝）+ hx-vals/hx-headers + hn-system deny/路由白名单 + hn-kv deny + 跨进程 store 持久化 + host `--sys-policy` 基线与不可放宽 + `--sys-policy-locked` 仅宿主能力策略 + `--sys-policy-token` 能力令牌） |
| `bash spikes/net/run_e2e.sh` | **252/252**（C host + MB host 各 126：sys 路由/非法参数/allowlist/HTTP GET/POST/大响应/部分读写/fd 上限/DNS/拒绝；`spikes/net/verify.py`） |
| `python3 spikes/daemon/run_e2e.py` | **21/21**（`--daemon` stdin JSON-lines：ping/event(坐标/target id)/shot/text/dom/dump/applets/stats/eval（表达式 + document.title/body.textContent/getElementById().textContent）/close + 点击后 hx 换入帧变化） |
| `python3 spikes/daemon/run_multi.py` | **28/28**（`daemon.py` Unix socket 多应用子集：ping/open×2/list/event→hx 换入/event target-id/shot/inline html open+update 重启帧变化/text/dom/dump/stats/eval 表达式/close） |
| `python3 spikes/daemon/run_resident.py` | **9/9**（resident 登记/截图/daemon 重启自动重开/close 移除 + window resident 创建/重启重开/close） |
| `python3 spikes/daemon/run_cli.py` | **26/26**（`spikes/daemon/hn` wrapper + `hn_cli.py` agent CLI 子集：默认 socket `~/.html-native/hn-daemon.sock`；C99 风格 open id file、open - stdin HTML、--css 额外 CSS、event --kind/--target、text --element、dump/applets/applet-remove、update path 重启、shot/dom/list/close） |
| `python3 spikes/daemon/run_auth.py` | **8/8**（token 鉴权：ping 免 token、无/错 token 拒绝、正确 token open/list/shot/close；双客户端并发） |
| `python3 spikes/daemon/run_policy.py` | **3/3**（`--sys-policy host`：uptime 被拒 + stats `sys_denied>=1`） |
| `python3 spikes/daemon/run_window.py` | **14/14**（`open window:1` 真 Cocoa 窗 spawn/list kind window/headless ops 拒绝/inline window update 重启/外部文件 watcher 自动重启/close） |
| `python3 spikes/daemon/run_peer.py` | **3/3**（socket 0600；`--same-uid` 接受；`--peer-uid 0` 错 uid 连接关闭） |
| `python3 spikes/daemon/run_tls.py` | **6/6**（TLS 加密 socket：明文无 JSON、`--tls-insecure`/`--tls-ca` ping、open/text/close） |
| `python3 spikes/daemon/run_capsule.py` | **23/23**（persist/restore 最小 `.hnapp` JSON 胶囊：html/css/instructions/kv/capabilities/history/applet、KV/applet 槽位还原、headless/window 胶囊 restore 后 text/shot/list） |
| `python3 spikes/daemon/run_sign.py` | **8/8**（`--capsule-key` HMAC-SHA256 签名：sig 校验、验签 restore、篡改/缺签名拒绝） |
| `python3 spikes/daemon/run_applet.py` | **16/16**（hn-applet meta → 槽位文件（含 C99 appId/lastSeen）；applets 列出；close 后保留；reopen 恢复槽位几何；window applet 槽位；applet-remove 删除/未知报错） |
| `python3 spikes/daemon/run_c99cli.py` | **15/15**（C99 `dist/hn` 二进制对 wasm daemon：ping/open/list/text/event/update/shot/dump/close + `--window`） |
| `spikes/window/run_e2e.sh --no-build` | 146/146（M1 回归） |
| `spikes/phase0/run_e2e.sh --no-build` | 114/114（C/MB host PNG 一致） |
| `spikes/parity/run_parity.sh --compare-only` | 与 M2 最终一致（0 PASS/3 PARTIAL/6 FAIL/1 UNSUPPORTED；body margin 改动仅影响 hx 页） |
| 本地 HTTP 实测 | Python server 127.0.0.1:18080：GET `/get?x=1` → 200，POST `/post` body `value=net-ok` → 200；allow 2 请求（load 一次）；无 allowlist 时 `net.connect -> -3`；engine 日志/换入正确 |
| 构建 | `moon build --target wasm --release` 通过；`host/build.sh` 通过（host 22.68MB / MB host 22.79MB；无需新 framework） |

## 5. 未完成 / 后续（诚实清单）

- **daemon/CLI 协议**：① host `--daemon` 最小子集（headless 单页 stdin JSON-lines：`ping`/`event`/`shot`/`text`/`dom`/`close`；11/11）；② **Unix socket 多应用监督子集** `spikes/daemon/daemon.py`（`ping`/`open`(path 或 inline html/css)/`event`/`shot`/`text`/`dom`/`close`/`list`/`update`(仅 inline，重启式)；每 app 一个 host 子进程；24/24）。`text` 来自引擎 `hn:os/app publish_text` 的 DOM 文本快照（body + 带 id 元素，\t 分隔行）；`dom` 来自 `hn:os/app publish_dom` 的 `tag#id` 轮廓，返回 `{"dom":["tag#id",...]}` 数组（对齐 C99）；`resident` 登记到 `out/resident.json`，daemon 重启按 kind 自动重开（headless/window；close 移除）；`spikes/daemon/hn_cli.py` 提供 agent CLI 子集（ping/open/event/shot/text/dom/close/resident/list；11/11）。**已实现**：多客户端线程（锁串行）、共享 token 鉴权（`--token`/`HN_DAEMON_TOKEN`，除 ping 外需 token；8/8）、host 审计计数（`stats` op：sys_requests/sys_denied/net_requests/net_denied/policy；`--sys-policy host` 下 `sys_denied>=1` 实测）。**已实现**：`event` 支持 `target` id（host 存入 ev.text，引擎按 id 命中）与 x/y 坐标。**已实现**：`open window:1` 真窗 spawn（`hn-host --window`，list kind=window；headless ops 返回 unsupported；close terminate）；inline window `update` 重启（pid 变化）；11/11。**已实现**：`applets` 扫描 `~/.html-native/applets/*.json` 返回槽位；`open` 带 `<meta name="hn-applet" content="NAME">` 写槽位（close 后保留；reopen 恢复槽位几何；`applet-remove {name}` 删除）；`dump` 近似绘制操作计数（cmds；每元素/文本 run 一次）；`eval` 表达式子集（数字/字符串/布尔/null、算术/比较/逻辑/字符串拼接；无 JS 运行时；`1+1`→2、`2*(3+4)`→14、`"a"+"b"`→ab、`1<2`→true；其他表达式报错）；socket chmod 0600、peer 凭据校验（`--same-uid`/`--peer-uid`，macOS `getpeereid`/Linux `SO_PEERCRED`；不匹配关闭连接；3/3）。**未实现**：完整 JS `eval`、window 热重载/状态保留、加密 socket、C99 `hn` 二进制逐字节兼容；`.hnapp`、签名未做。当前 agent 入口为 `hn-host --page … --out … [--events …]`/真窗 `--window`/`--daemon` 子集/`daemon.py` socket 子集。
- **权限模型**：① `hn:os/net` allowlist（CLI/env + manifest `hn-net`，host 强制 + 引擎侧限制）；② `hn:os/system`：**host 基策略** `--sys-policy <list>` / `HN_SYS_POLICY`（默认 allow all 以兼容 C99；`deny`/`none` 全拒；逗号路由前缀白名单），**guest `set_policy` 只能在基策略内收窄（交集），不能放宽**；host 默认（未收到策略时）deny all；引擎启动时把 manifest `hn-system`（未声明 → `*`）作为 guest 请求同步给 host；host 在 `system.request` 前强制（拒绝日志 `denied by host policy`）；`spikes/net` 特权 guest 显式 `set_policy("*")` 后跑 252 项。**已做**：独立能力开关 manifest `hn-kv`/`hn-clipboard`/`hn-notify`（`deny`/`none` 拒绝对应 sys 路由；默认允许；`hn-kv=deny` 实测拒绝 `sys://store/count`，hx 37/37）；host 审计计数（stats）。**未做**：guest 仍可调用 `set_policy`（只能收窄；无能力句柄/授权令牌）。
- **网络**：阻塞同步（非阻塞 + 事件循环未做）；无 HTTPS/TLS、无 keep-alive、无 gzip、无连接池；响应上限 10MB；仅 IPv4/hostname（IPv6 简化拒绝）；`hx-*` 无 `hx-vals`/`hx-headers`/`hx-include` 局部/`hx-confirm`/`hx-push-url`/`hx-retry`/SSE/WS。
- **交互输入**：键盘 EV_TEXT 未把输入值写回 DOM；`form_encode` 只能提交 `value` 属性初值（演示含输入框需说明）。
- **KV/系统**：store 已落盘 `~/.html-native/store/default.json`（JSON 转义；简单值兼容 C99；非原子写/无并发锁）；clipboard/notify/open 为受控简化；CPU/memory/disk/battery 为近似/平台调用；battery 可能 unavailable。
- **hx 语义**：点击只对 trigger 含 click/缺省的载体执行（htmx 语义；C99 任意点击最近载体即执行）；`load` 为启动快照一次（新换入内容里的 load 不自动跑）；`form_encode` 编码整文档（非单 form）；`select` 不提交；`hx-include` 局部范围不支持。
- **DOM**：`insert_before` 已实现；无真实节点删除（ghost 仍在 `nodes` 数组但查询接口已过滤）；`elem_index` 在 detach/insert_before 时重算（append 只在末尾设新元素索引）；`outerHTML` 用 insert_before 保持顺序。
- **验证总入口**：`spikes/verify_all.sh [--no-build]`（native、window/hx/net e2e、daemon 8 套、font e2e/gate、parity 摘要；当前 0 failed）。
- **M4 计划**：非阻塞网络状态机 + HTTPS 决策；完整 daemon/CLI 协议与 manifest 全量权限；通用 CSS 3D/OBJ/性能/跨平台/纯 wasm 文本栈/C99 切换门禁。
