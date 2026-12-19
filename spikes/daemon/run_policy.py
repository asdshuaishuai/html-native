#!/usr/bin/env python3
"""Host daemon stats: denied sys:// counted under --sys-policy."""
import json, subprocess, sys, time
ROOT = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))))
import os; os.chdir(ROOT)
cmd = ["./host/build/hn-host", "--daemon", "--sys-policy", "host", "--page", "examples/hx-test-load.html",
       "--app-root", "examples", "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm",
       "--width", "360", "--height", "140", "--timeout-ms", "0"]
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
time.sleep(0.7)
def call(o):
    p.stdin.write(json.dumps(o) + "\n"); p.stdin.flush()
    return json.loads(p.stdout.readline())
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
r = call({"op": "stats"})
check("stats ok", r and r.get("ok"))
check("sys_denied >= 1 (uptime denied by base host)", r.get("sys_denied", 0) >= 1)
check("policy list", r.get("policy") == "list")
call({"op": "close"})
try: p.wait(timeout=2)
except Exception: p.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
