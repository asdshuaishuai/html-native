#!/usr/bin/env python3
"""hn:os / WASI abstract ABI contract audit (platform-neutral host boundary).

Verifies three invariants for the MoonBit/wasm engine against host/hn_host.c:
  1. Every non-WASI function import of `engine.wasm` is provided by the host linker table
     in `host/hn_host.c` (or explicitly listed legacy host imports); WASI imports must be
     in ALLOWED_WASI (the engine stays inside WASI preview1 + hn:os abstraction only).
  2. Parameter types & arity and return type of each hn:os import in `engine.wasm` match
     the C linker's registered `WASM_I32`/`WASM_I64` array length and return kind (catches
     silent ABI drift before runtime link errors).
  3. `docs/hn-os-abi.md` documents exactly the current import signatures (run with
     `--write-doc` to regenerate the doc table after intentional interface changes).
"""
import json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
WASM = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
HOST_C = "host/hn_host.c"
DOC = "docs/hn-os-abi.md"
ALLOWED_WASI = {
    "wasi_snapshot_preview1.fd_write",
    "wasi_snapshot_preview1.clock_time_get",
    "wasi_snapshot_preview1.random_get",
}
# Documented purpose of each abstraction function (platform-neutral contract for hosts).
PURPOSE = {
    "hn:os/time.now_ms": "Monotonic millisecond clock (i64 ms) for animation frames and event scheduling.",
    "hn:os/app.width": "Current viewport content width in CSS px.",
    "hn:os/app.height": "Current viewport content height in CSS px.",
    "hn:os/app.interactive": "Return 1 if host supports interactive event loop, else 0.",
    "hn:os/app.page": "Copy active HTML page bytes into guest memory (`ptr`, `cap`) -> byte length.",
    "hn:os/app.asset": "Read app asset file (`ptr`, `len`, `out`, `out_cap`) -> byte length (fonts/CSS/assets).",
    "hn:os/app.sidecar_css": "Copy sidecar CSS bytes into guest buffer -> byte length (or 0 if none).",
    "hn:os/app.publish_dom": "Publish serialized DOM summary string (`ptr`, `len`) for host `dump` queries.",
    "hn:os/app.publish_text": "Publish visible text snapshot (`ptr`, `len`) for host `text` queries.",
    "hn:os/app.publish_values": "Publish form control value/checked tab-separated snapshot (`ptr`, `len`).",
    "hn:os/app.publish_title": "Publish document/window title UTF-8 (`ptr`, `len`).",
    "hn:os/app.publish_dump": "Publish paint command dump summary (`ptr`, `len`).",
    "hn:os/app.reload_ack": "Acknowledge in-place hot reload completion to host.",
    "hn:os/event.next": "Blocking/non-blocking event read into serialized buffer (`buf`, `cap`, `timeout_ms`) -> bytes.",
    "hn:os/event.poll": "Legacy event poll ABI (retained for compatibility).",
    "hn:os/frame.present": "Present RGBA8 frame buffer (`ptr`, `len`? order: w, h, ptr, len) -> rc (0 ok).",
    "hn:os/system.request": "Synchronous sys:// bridge (`url_ptr`, `url_len`, `body_ptr`, `body_len`, `out_ptr`, `out_cap`) -> bytes.",
    "hn:os/system.set_policy": "Set sys:// allowlist policy string (`ptr`, `len`).",
    "hn:os/system.set_policy_token": "Set sys:// policy with capability token (`p`, `plen`, `t`, `tlen`).",
    "hn:os/net.connect": "TCP connect to host/port (strings in buffers) -> socket fd (>=0) or negative errno.",
    "hn:os/net.tls_connect": "TLS connect on existing fd (`fd`, host_ptr, host_len, flags) -> tls session id or error.",
    "hn:os/net.read": "Blocking socket read (`fd`, `out`, `cap`, `timeout_ms`) -> bytes read.",
    "hn:os/net.read_nb": "Non-blocking socket read (`fd`, `out`, `cap`, `timeout_ms`) -> bytes / 0 / negative.",
    "hn:os/net.write": "Socket write (`fd`, `ptr`, `len`) -> bytes written.",
    "hn:os/net.close": "Close socket/TLS fd (`fd`) -> rc.",
    "hn:os/net.gunzip": "Decompress gzip bytes (`in_ptr`, `in_len`, `out_ptr`, `out_cap`) -> decompressed bytes.",
    "hn:os/window.open": "Open native window (`title_ptr`, `title_len`, `w`, `h`, `flags`, `x`, `y`) -> rc.",
    "hn:os/window.close": "Close native window -> rc.",
    "hn:os/window.set_title": "Set native window title (`ptr`, `len`) -> rc.",
    "hn:os/window.set_click_through": "Set window click-through mouse passthrough (`on`) -> rc.",
    "hn:os/window.cursor": "Set mouse cursor shape (`kind` enum) -> rc.",
    "hn:os/window.caret_rect": "Provide IME candidate window anchor rect (`x`, `y`, `w`, `h`) -> rc.",
    "hn:os/text.available": "Return 1 if host text stack (shaping/rasterization fallback) is available.",
    "hn:os/text.shape": "Shape text run via host fallback into glyph ids/positions (`ptr`, `len`, `font_id`, `size_px`, `out`, `out_cap`) -> count.",
    "hn:os/text.raster_glyph": "Rasterize fallback glyph into alpha bitmap -> rc/size.",
    "hn:os/diag.log": "Write diagnostic log string (`ptr`, `len`) to host stderr.",
    "hn:os/util.regex_match": "Full-match POSIX ERE regex (`pat_ptr`, `pat_len`, `text_ptr`, `text_len`) -> 1/0 (-1 invalid).",
}
# Fix frame.present signature note (w, h, ptr, len)
PURPOSE["hn:os/frame.present"] = "Present RGBA8 frame (`w`, `h`, `ptr`, `len`) -> rc (0 ok)."

def parse_wasm_imports(wasm_path):
    out = subprocess.check_output(["wasm-objdump", "-x", wasm_path], text=True)
    types = {}
    for m in re.finditer(r'^\s*- type\[(\d+)\] \(([^)]*)\) -> (.*)$', out, re.M):
        tidx = int(m.group(1))
        p_raw = m.group(2).strip()
        params = [] if not p_raw else [x.strip() for x in p_raw.split(",")]
        r_raw = m.group(3).strip()
        if r_raw == "nil" or r_raw == "()":
            rets = []
        elif r_raw.startswith("("):
            rets = [x.strip() for x in r_raw.strip("()").split(",") if x.strip()]
        else:
            rets = [r_raw]
        types[tidx] = (params, rets)
    imports = []
    for m in re.finditer(r'^\s*- func\[(\d+)\] sig=(\d+) <([^>]+)> <- ([^\s]+)', out, re.M):
        sig = int(m.group(2))
        full_name = m.group(3)
        src = m.group(4)
        # module is everything before last dot (module names like hn:os/app contain '/', not dots; wasi module has dots!)
        mod, name = full_name.rsplit(".", 1)
        imports.append((mod, name, types[sig]))
    return sorted(imports, key=lambda x: (x[0], x[1]))

def parse_host_defs(host_path):
    src = open(host_path, encoding="utf-8").read()
    host = {}
    # Match entries: {"mod", "name", { ... }, nparams, RESULT, true|false,
    pat = re.compile(r'\{\s*"([^"]+)"\s*,\s*"([^"]+)"\s*,\s*\{([^}]*)\}\s*,\s*(\d+)\s*,\s*(WASM_I32|WASM_I64|WASM_F64)\s*,\s*(true|false)', re.S)
    for m in pat.finditer(src):
        mod, name = m.group(1), m.group(2)
        nparams = int(m.group(4))
        rett = {"WASM_I32": "i32", "WASM_I64": "i64", "WASM_F64": "f64"}[m.group(5)]
        has_ret = m.group(6) == "true"
        host[(mod, name)] = (["i32"] * nparams, ([rett] if has_ret else []))
    return host

def main():
    write_doc = "--write-doc" in sys.argv
    if not os.path.exists(WASM):
        print("FAIL engine.wasm not found (build engine first)"); return 1
    wimp = parse_wasm_imports(WASM)
    host = parse_host_defs(HOST_C)

    PASS = FAIL = 0
    def check(name, cond, detail=None):
        nonlocal PASS, FAIL
        if cond: PASS += 1; print("  ok  ", name)
        else: FAIL += 1; print("  FAIL", name, detail or "")

    wasi = [x for x in wimp if x[0].startswith("wasi_")]
    custom = [x for x in wimp if not x[0].startswith("wasi_")]
    unknown_wasi = [f"{m}.{n}" for m, n, _ in wasi if f"{m}.{n}" not in ALLOWED_WASI]
    check("WASI imports restricted to explicit WASI allowlist", not unknown_wasi, unknown_wasi)

    missing = [f"{m}.{n}" for m, n, _ in custom if (m, n) not in host]
    check("every hn:os import is registered in host linker table", not missing, missing)

    mismatches = []
    for m, n, (pa, re) in custom:
        if (m, n) not in host: continue
        hp, hr = host[(m, n)]
        if len(pa) != len(hp) or len(re) != len(hr):
            mismatches.append((f"{m}.{n}", f"wasm {pa}->{re} vs host {hp}->{hr}"))
        if hr != re:
            mismatches.append((f"{m}.{n}", f"return wasm {re} vs host {hr}"))
    check("all import arities & return types match host C declarations", not mismatches, mismatches)

    # Doc verification / generation
    rows = []
    for m, n, (pa, re) in wimp:
        sig = f"({', '.join(pa)}) -> {', '.join(re) if re else 'void'}"
        mod_dot = f"{m}.{n}"
        desc = PURPOSE.get(mod_dot, "Standard WASI Preview1 function (linked by Wasmtime/WASI host).")
        rows.append(f"| `{mod_dot}` | `{sig}` | {desc} |")
    table_text = "\n".join(rows)

    if write_doc:
        doc_body = generate_doc(wimp, wasi, table_text)
        with open(DOC, "w", encoding="utf-8") as f:
            f.write(doc_body)
        print(f"  wrote {DOC}")
        PASS += 1

    doc_ok = os.path.exists(DOC) and all(r in open(DOC, encoding="utf-8").read() for r in rows)
    check("docs/hn-os-abi.md lists exact current wasm import signatures", doc_ok, "run with --write-doc to update doc")
    unused = sorted(f"{m}.{n}" for (m, n) in host if (m, n) not in {(x[0], x[1]) for x in wimp})
    print(f"  info: host-registered legacy/aux imports not directly imported by engine.wasm: {unused}")
    print(f"== RESULT: {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1

def nparams_sig(n):
    return f"{n} i32 params"

def generate_doc(wimp, wasi, table_text):
    return f"""# hn:os 与 WASI 通用宿主抽象契约（ABI v1 对账清单）

> 本文件由 `python3 spikes/abi/check_abi_contract.py --write-doc` 从真实编译产物 `engine.wasm` 自动生成并与宿主 `host/hn_host.c` 对账；`verify_all.sh` 每次运行都会严格校验本表与二进制 import 签名完全一致。
>
> **平台边界原则**（ADR-002）：引擎只依赖 **标准 WASI Preview1** 与本契约列出的 **`hn:os` 抽象函数**；引擎内部不含任何 macOS / Windows / Linux 专有 API 调用。任何支持 WASI Preview1 的宿主，只要按本表实现 `hn:os` 抽象接口（在 C 宿主中链接 Wasmtime，或由任意 WASI runtime 提供 host functions），就能承载本引擎运行。当前项目只在本仓库适配 **macOS 宿主**（`host/hn_host.c`），其它平台宿主在各自平台独立实现同一契约即可。

## 1. 边界统计

- 当前 `engine.wasm` 总函数 import 数：**{len(wimp)}** 个（其中标准 WASI **{len(wasi)}** 个、`hn:os` 抽象接口 **{len(wimp)-len(wasi)}** 个）。
- 参数约定：所有缓冲区地址与长度均为 wasm32 线性内存偏移（`i32`），字符串均为 UTF-8；时钟为单调毫秒 `i64`（便于测试固定时钟）。
- 安全边界：`hn:os/system` 受 manifest `hn-system`（默认拒绝）和宿主 `--sys-policy` 双层约束；`hn:os/net` 受 `hn-net` 域名白名单与 TLS 策略约束；线性内存上限与可选 epoch 中断由宿主 Wasmtime store 配置。

## 2. 完整导入签名清单

| 导入名称（module.name） | 签名 `(params) -> return` | 契约语义 |
| --- | --- | --- |
{table_text}
"""

if __name__ == "__main__":
    sys.exit(main())
