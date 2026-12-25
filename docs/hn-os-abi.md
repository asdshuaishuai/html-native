# hn:os 与 WASI 通用宿主抽象契约（ABI v1 对账清单）

> 本文件由 `python3 spikes/abi/check_abi_contract.py --write-doc` 从真实编译产物 `engine.wasm` 自动生成并与宿主 `host/hn_host.c` 对账；`verify_all.sh` 每次运行都会严格校验本表与二进制 import 签名完全一致。
>
> **平台边界原则**（ADR-002）：引擎只依赖 **标准 WASI Preview1** 与本契约列出的 **`hn:os` 抽象函数**；引擎内部不含任何 macOS / Windows / Linux 专有 API 调用。任何支持 WASI Preview1 的宿主，只要按本表实现 `hn:os` 抽象接口（在 C 宿主中链接 Wasmtime，或由任意 WASI runtime 提供 host functions），就能承载本引擎运行。当前项目只在本仓库适配 **macOS 宿主**（`host/hn_host.c`），其它平台宿主在各自平台独立实现同一契约即可。

## 1. 边界统计

- 当前 `engine.wasm` 总函数 import 数：**36** 个（其中标准 WASI **1** 个、`hn:os` 抽象接口 **35** 个）。
- 参数约定：所有缓冲区地址与长度均为 wasm32 线性内存偏移（`i32`），字符串均为 UTF-8；时钟为单调毫秒 `i64`（便于测试固定时钟）。
- 安全边界：`hn:os/system` 受 manifest `hn-system`（默认拒绝）和宿主 `--sys-policy` 双层约束；`hn:os/net` 受 `hn-net` 域名白名单与 TLS 策略约束；线性内存上限与可选 epoch 中断由宿主 Wasmtime store 配置。

## 2. 完整导入签名清单

| 导入名称（module.name） | 签名 `(params) -> return` | 契约语义 |
| --- | --- | --- |
| `hn:os/app.asset` | `(i32, i32, i32, i32) -> i32` | Read app asset file (`ptr`, `len`, `out`, `out_cap`) -> byte length (fonts/CSS/assets). |
| `hn:os/app.height` | `() -> i32` | Current viewport content height in CSS px. |
| `hn:os/app.interactive` | `() -> i32` | Return 1 if host supports interactive event loop, else 0. |
| `hn:os/app.page` | `(i32, i32) -> i32` | Copy active HTML page bytes into guest memory (`ptr`, `cap`) -> byte length. |
| `hn:os/app.publish_dom` | `(i32, i32) -> i32` | Publish serialized DOM summary string (`ptr`, `len`) for host `dump` queries. |
| `hn:os/app.publish_dump` | `(i32, i32) -> i32` | Publish paint command dump summary (`ptr`, `len`). |
| `hn:os/app.publish_text` | `(i32, i32) -> i32` | Publish visible text snapshot (`ptr`, `len`) for host `text` queries. |
| `hn:os/app.publish_title` | `(i32, i32) -> i32` | Publish document/window title UTF-8 (`ptr`, `len`). |
| `hn:os/app.publish_values` | `(i32, i32) -> i32` | Publish form control value/checked tab-separated snapshot (`ptr`, `len`). |
| `hn:os/app.reload_ack` | `(i32) -> i32` | Acknowledge in-place hot reload completion to host. |
| `hn:os/app.sidecar_css` | `(i32, i32) -> i32` | Copy sidecar CSS bytes into guest buffer -> byte length (or 0 if none). |
| `hn:os/app.width` | `() -> i32` | Current viewport content width in CSS px. |
| `hn:os/diag.log` | `(i32, i32) -> void` | Write diagnostic log string (`ptr`, `len`) to host stderr. |
| `hn:os/event.next` | `(i32, i32, i32) -> i32` | Blocking/non-blocking event read into serialized buffer (`buf`, `cap`, `timeout_ms`) -> bytes. |
| `hn:os/frame.present` | `(i32, i32, i32, i32) -> i32` | Present RGBA8 frame (`w`, `h`, `ptr`, `len`) -> rc (0 ok). |
| `hn:os/net.close` | `(i32) -> void` | Close socket/TLS fd (`fd`) -> rc. |
| `hn:os/net.connect` | `(i32, i32, i32) -> i32` | TCP connect to host/port (strings in buffers) -> socket fd (>=0) or negative errno. |
| `hn:os/net.gunzip` | `(i32, i32, i32, i32) -> i32` | Decompress gzip bytes (`in_ptr`, `in_len`, `out_ptr`, `out_cap`) -> decompressed bytes. |
| `hn:os/net.read` | `(i32, i32, i32) -> i32` | Blocking socket read (`fd`, `out`, `cap`, `timeout_ms`) -> bytes read. |
| `hn:os/net.read_nb` | `(i32, i32, i32) -> i32` | Non-blocking socket read (`fd`, `out`, `cap`, `timeout_ms`) -> bytes / 0 / negative. |
| `hn:os/net.tls_connect` | `(i32, i32, i32) -> i32` | TLS connect on existing fd (`fd`, host_ptr, host_len, flags) -> tls session id or error. |
| `hn:os/net.write` | `(i32, i32, i32) -> i32` | Socket write (`fd`, `ptr`, `len`) -> bytes written. |
| `hn:os/system.request` | `(i32, i32, i32, i32, i32, i32) -> i32` | Synchronous sys:// bridge (`url_ptr`, `url_len`, `body_ptr`, `body_len`, `out_ptr`, `out_cap`) -> bytes. |
| `hn:os/system.set_policy` | `(i32, i32) -> i32` | Set sys:// allowlist policy string (`ptr`, `len`). |
| `hn:os/system.set_policy_token` | `(i32, i32, i32, i32) -> i32` | Set sys:// policy with capability token (`p`, `plen`, `t`, `tlen`). |
| `hn:os/text.available` | `() -> i32` | Return 1 if host text stack (shaping/rasterization fallback) is available. |
| `hn:os/text.raster_glyph` | `(i32, i32, i32, i32, i32) -> i32` | Rasterize fallback glyph into alpha bitmap -> rc/size. |
| `hn:os/text.shape` | `(i32, i32, i32, i32, i32, i32, i32, i32, i32) -> i32` | Shape text run via host fallback into glyph ids/positions (`ptr`, `len`, `font_id`, `size_px`, `out`, `out_cap`) -> count. |
| `hn:os/time.now_ms` | `() -> i64` | Monotonic millisecond clock (i64 ms) for animation frames and event scheduling. |
| `hn:os/util.regex_match` | `(i32, i32, i32, i32) -> i32` | Full-match POSIX ERE regex (`pat_ptr`, `pat_len`, `text_ptr`, `text_len`) -> 1/0 (-1 invalid). |
| `hn:os/window.caret_rect` | `(i32, i32, i32, i32) -> i32` | Provide IME candidate window anchor rect (`x`, `y`, `w`, `h`) -> rc. |
| `hn:os/window.close` | `() -> void` | Close native window -> rc. |
| `hn:os/window.cursor` | `(i32) -> void` | Set mouse cursor shape (`kind` enum) -> rc. |
| `hn:os/window.open` | `(i32, i32, i32, i32, i32, i32, i32) -> i32` | Open native window (`title_ptr`, `title_len`, `w`, `h`, `flags`, `x`, `y`) -> rc. |
| `hn:os/window.set_title` | `(i32, i32) -> void` | Set native window title (`ptr`, `len`) -> rc. |
| `wasi_snapshot_preview1.fd_write` | `(i32, i32, i32, i32) -> i32` | Standard WASI Preview1 function (linked by Wasmtime/WASI host). |
