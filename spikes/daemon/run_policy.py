#!/usr/bin/env python3
"""Host daemon stats: denied sys:// counted under --sys-policy."""
import json, subprocess, sys, time
ROOT = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))))
import os; os.chdir(ROOT)
cmd = ["./host/build/hn-host", "--daemon", "--sys-policy", "host", "--page", "spikes/daemon/policy-probe.html",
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
# Default-deny check: page WITHOUT <meta name="hn-system"> must NOT reach sys:// even with allow-all host policy.
cmd2 = ["./host/build/hn-host", "--daemon", "--page", "spikes/daemon/undeclared-sys-probe.html",
        "--app-root", ".", "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm",
        "--width", "360", "--height", "140", "--timeout-ms", "0"]
p2 = subprocess.Popen(cmd2, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
try:
    time.sleep(0.8)
    p2.stdin.write('{"op":"text","element":"box"}\n'); p2.stdin.flush()
    r2 = json.loads(p2.stdout.readline())
    check("undeclared hn-system defaults to deny (box text stays 'untouched') got=%s" % r2, r2.get("text") == "untouched")
    p2.stdin.write('{"op":"close"}\n'); p2.stdin.flush()
    err2 = p2.stderr.read()
    check("undeclared hn-system denial logged in stderr", "not allowed by manifest hn-system" in err2)
finally:
    try: p2.kill()
    except Exception: pass

# sys://open unsafe scheme (javascript:) is rejected even without HN_GUI_DRYRUN (cannot spawn browser).
os.environ.pop("HN_GUI_DRYRUN", None)
open("spikes/daemon/open-unsafe-probe.html", "w").write(
    '<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-system" content="open"></head><body><div id="o" hx-get="sys://open?url=javascript:alert(1)" hx-trigger="load">x</div></body></html>')
cmd3 = ["./host/build/hn-host", "--daemon", "--page", "spikes/daemon/open-unsafe-probe.html",
        "--app-root", ".", "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm",
        "--width", "360", "--height", "140", "--timeout-ms", "0"]
p3 = subprocess.Popen(cmd3, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
try:
    time.sleep(0.8)
    p3.stdin.write('{"op":"close"}\n'); p3.stdin.flush()
    err3 = p3.stderr.read()
    check("sys://open rejects javascript: scheme without launching GUI", "rejected unsafe or missing url" in err3)
finally:
    try: p3.kill()
    except Exception: pass

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)

# Default-deny check: page WITHOUT <meta name="hn-system"> must NOT reach sys:// even with allow-all host policy.
cmd2 = ["./host/build/hn-host", "--daemon", "--page", "spikes/daemon/undeclared-sys-probe.html",
        "--app-root", ".", "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm",
        "--width", "360", "--height", "140", "--timeout-ms", "0"]
p2 = subprocess.Popen(cmd2, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
try:
    time.sleep(0.8)
    p2.stdin.write('{"op":"text","element":"box"}\n'); p2.stdin.flush()
    r2 = json.loads(p2.stdout.readline())
    check("undeclared hn-system defaults to deny (box text stays 'untouched') got=%s" % r2, r2.get("text") == "untouched")
    p2.stdin.write('{"op":"close"}\n'); p2.stdin.flush()
    err2 = p2.stderr.read()
    check("undeclared hn-system denial logged in stderr", "not allowed by manifest hn-system" in err2)
finally:
    try: p2.kill()
    except Exception: pass
