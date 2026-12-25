#!/usr/bin/env python3
"""Host sandbox resource-limit tests (ADR-002 Phase 1 security hardening):
Generates minimal valid WASM modules directly in Python (no external wat2wasm dependency):
  1. infinite loop module -> interrupted by epoch deadline (`wasm trap: interrupt`), does not hang host;
  2. memory-bomb module (tries to grow 40 x 8 MiB = 320 MiB) ->
     - with --max-memory-mb 64: growth capped by store limiter, guest traps (`unreachable`), non-zero exit;
     - with --max-memory-mb 1024: growth allowed and completes normally (exit 0).
  3. Long idle interactive session (`hx-trigger="every 1s"` for 7s) is NOT falsely killed by exec budget.
"""
import os, subprocess, sys, tempfile, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")

def leb(n):
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n: out.append(b | 0x80)
        else: out.append(b); break
    return bytes(out)

def section(sid, payload):
    return bytes([sid]) + leb(len(payload)) + payload

hdr = b'\x00asm\x01\x00\x00\x00'
typ = section(1, b'\x01\x60\x00\x00')       # () -> ()
fun = section(3, b'\x01\x00')               # func type 0
exp = section(7, b'\x01\x06_start\x00\x00') # export _start func 0

body_loop = b'\x00\x03\x40\x0c\x00\x0b\x0b'  # locals=0, loop void, br 0, end, end
loop_wasm = hdr + typ + fun + exp + section(10, b'\x01' + leb(len(body_loop)) + body_loop)

ops = (b'\x41\x80\x01\x40\x00\x41\x00\x48\x04\x40\x00\x0b'  # grow(128) <0 -> unreachable
       b'\x20\x00\x41\x01\x6a\x21\x00'                      # i++
       b'\x20\x00\x41\x28\x49\x0d\x00')                     # br_if i < 40
body_bomb = b'\x01\x01\x7f' + b'\x03\x40' + ops + b'\x0b' + b'\x0b'
mem_sec = section(5, b'\x01' + b'\x01' + leb(1) + leb(32768))  # memory min=1, max=32768 pages
bomb_wasm = hdr + typ + fun + mem_sec + exp + section(10, b'\x01' + leb(len(body_bomb)) + body_bomb)

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

with tempfile.TemporaryDirectory(prefix="hn_sandbox_") as d:
    lp = os.path.join(d, "loop.wasm")
    bp = os.path.join(d, "bomb.wasm")
    open(lp, "wb").write(loop_wasm)
    open(bp, "wb").write(bomb_wasm)

    t0 = time.time()
    r = subprocess.run([HOST, "--wasm", lp, "--html", "<p>x</p>", "--exec-budget-ms", "400", "--timeout-ms", "0"],
                       capture_output=True, text=True, timeout=15)
    dt = time.time() - t0
    check("infinite loop trapped by epoch interruption", r.returncode != 0 and "trap: interrupt" in r.stderr, (r.returncode, r.stderr[-300:]))
    check("infinite loop terminated promptly (<6s wall)", dt < 6.0, dt)

    r1 = subprocess.run([HOST, "--wasm", bp, "--html", "<p>x</p>", "--max-memory-mb", "64", "--exec-budget-ms", "3000", "--timeout-ms", "0"],
                        capture_output=True, text=True, timeout=15)
    check("memory bomb (320 MiB) blocked by --max-memory-mb 64", r1.returncode != 0 and "unreachable" in r1.stderr, r1.stderr[-300:])

    r2 = subprocess.run([HOST, "--wasm", bp, "--html", "<p>x</p>", "--max-memory-mb", "1024", "--exec-budget-ms", "5000", "--timeout-ms", "0"],
                        capture_output=True, text=True, timeout=15)
    check("same 320 MiB growth allowed with --max-memory-mb 1024", r2.returncode == 0, r2.stderr[-300:])

    ev = os.path.join(d, "idle.events")
    open(ev, "w").write("wait 7000\nclose\n")
    r3 = subprocess.run([HOST, "--page", "examples/hx-test-every.html", "--app-root", "examples", "--wasm", ENGINE,
                         "--events", ev, "--out", os.path.join(d, "idle.png"), "--timeout-ms", "0", "--exec-budget-ms", "1500"],
                        capture_output=True, text=True, timeout=25)
    check("7s idle interactive polling app not killed by 1500ms exec budget (deadline refreshes on host calls)",
          r3.returncode == 0 and "trap: interrupt" not in r3.stderr and r3.stderr.count("hx: GET sys://uptime") >= 4, r3.stderr[-400:])

    # Larger bomb (80 x 8 MiB = 640 MiB) with default limits (no flags) must also be capped by default 512 MiB limiter.
    ops80 = (b'\x41\x80\x01\x40\x00\x41\x00\x48\x04\x40\x00\x0b'
             b'\x20\x00\x41\x01\x6a\x21\x00'
             b'\x20\x00\x41\x50\x49\x0d\x00')  # 0x50 = 80
    body80 = b'\x01\x01\x7f' + b'\x03\x40' + ops80 + b'\x0b' + b'\x0b'
    bomb80 = hdr + typ + fun + mem_sec + exp + section(10, b'\x01' + leb(len(body80)) + body80)
    bp80 = os.path.join(d, "bomb80.wasm")
    open(bp80, "wb").write(bomb80)
    r4 = subprocess.run([HOST, "--wasm", bp80, "--html", "<p>x</p>", "--timeout-ms", "0"], capture_output=True, text=True, timeout=15)
    check("default 512 MiB memory limiter blocks 640 MiB bomb without explicit flags", r4.returncode != 0 and "unreachable" in r4.stderr, r4.stderr[-300:])

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
