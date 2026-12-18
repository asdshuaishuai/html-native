# M3 host ABI e2e：`hn:os/system` + `hn:os/net`

`bash spikes/net/run_e2e.sh` 构建 `net_guest.wasm`（若缺）并运行 `verify.py`，覆盖 **C 宿主 + MoonBit 宿主各 126 项 = 252 checks**：

- `sys://` 路由：host/uptime/cpu/memory|mem/disk/battery|power/info/store get/set/count（query/form body/优先级/转义/空/覆盖）/clipboard/open/notify；未知路由/非 sys URL → -1；page 语义（完整长度、cap 0/4 截断）；参数/缓冲非法 → -2/-4；负长度/超大长度/NUL/越界指针。
- `hn:os/net`：allowlist 拒绝/允许（大小写、env、flag 优先级、`*`、空=拒绝）、HTTP GET 小/128KiB/空、POST echo、部分写/小读/EOF、幂等 close、无效 fd、连接拒绝、非法端口/host、DNS 失败、fd 表上限 16 + 槽复用。
- `server.py` 本地 HTTP/1.1 服务；日志/输出在 `out/`（不入库）；guest 在 `cmd/net_guest/`。

注意：`hn:os/net` 为同步阻塞首版；`spikes/hx/run_e2e.sh` 另覆盖引擎 hx/HTTP 集成（22/22）。
