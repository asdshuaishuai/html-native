#!/usr/bin/env python3
"""Multi-app Unix socket daemon subset e2e (ping/open/event/shot/close/list)."""
import hashlib, json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock_path = os.path.join(OUT, "m3-test.sock")
for p in (sock_path,):
    try: os.unlink(p)
    except FileNotFoundError: pass
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock_path,
                           "--app-root", "examples"], cwd=ROOT)
for _ in range(50):
    if os.path.exists(sock_path): break
    time.sleep(0.1)
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock_path)
f = s.makefile("rwb", buffering=0)
def call(obj):
    f.write((json.dumps(obj) + "\n").encode())
    line = f.readline()
    return json.loads(line) if line else None
try:
    r = call({"op": "ping"}); check("ping", r and r.get("ok") and r.get("apps") == 0)
    r = call({"op": "open", "id": "a", "path": "examples/hx-test-get.html", "w": 360, "h": 180})
    check("open a", r and r.get("ok") and r.get("id") == "a" and r.get("pid", 0) > 0)
    r = call({"op": "open", "id": "b", "path": "examples/hx-test-load.html", "w": 360, "h": 140})
    check("open b", r and r.get("ok") and r.get("id") == "b")
    r = call({"op": "list"}); check("list 2 apps", r and r.get("ok") and len(r.get("apps", [])) == 2)
    r = call({"op": "shot", "id": "a", "path": f"{OUT}/multi_a_before.png"})
    check("shot a before", r and r.get("ok") and os.path.exists(f"{OUT}/multi_a_before.png"))
    r = call({"op": "event", "id": "a", "kind": "click", "x": 180, "y": 34}); check("event a click", r and r.get("ok"))
    time.sleep(0.5)
    r = call({"op": "event", "id": "a", "kind": "click", "target": "go"}); check("event target-id accepted", r and r.get("ok"))
    time.sleep(0.3)
    r = call({"op": "shot", "id": "a", "path": f"{OUT}/multi_a_after.png"})
    check("shot a after", r and r.get("ok"))
    b1 = hashlib.sha256(open(f"{OUT}/multi_a_before.png", "rb").read()).hexdigest()
    b2 = hashlib.sha256(open(f"{OUT}/multi_a_after.png", "rb").read()).hexdigest()
    check("a frame changed after click (hx)", b1 != b2)
    r = call({"op": "shot", "id": "b", "path": f"{OUT}/multi_b.png"})
    check("shot b", r and r.get("ok") and os.path.exists(f"{OUT}/multi_b.png"))
    # inline html open + update（重启式）
    r = call({"op": "open", "id": "c", "html": "<div id=\"o\">old-inline</div>", "w": 300, "h": 120})
    check("open inline html", r and r.get("ok") and r.get("id") == "c")
    r = call({"op": "shot", "id": "c", "path": f"{OUT}/multi_c_old.png"})
    check("shot inline old", r and r.get("ok"))
    r = call({"op": "update", "id": "c", "html": "<div id=\"o\">new-inline</div>"})
    check("update inline (restart)", r and r.get("ok") and r.get("reloaded") is True)
    r = call({"op": "shot", "id": "c", "path": f"{OUT}/multi_c_new.png"})
    check("shot inline new", r and r.get("ok"))
    c1 = hashlib.sha256(open(f"{OUT}/multi_c_old.png", "rb").read()).hexdigest()
    c2 = hashlib.sha256(open(f"{OUT}/multi_c_new.png", "rb").read()).hexdigest()
    check("inline update changed frame", c1 != c2)
    r = call({"op": "text", "id": "a", "element": "out"}); check("text a out", r and r.get("ok") is True and r.get("text") and "placeholder" not in r.get("text", ""))
    r = call({"op": "text", "id": "c", "element": "o"}); check("text c updated inline", r and r.get("ok") is True and r.get("text") == "new-inline")
    r = call({"op": "close", "id": "c"}); check("close c", r and r.get("ok"))
    r = call({"op": "dom", "id": "a"}); check("dom a outline", r and r.get("ok") is True and "div#out" in r.get("dom", ""))
    r = call({"op": "stats", "id": "a"}); check("stats a sys_requests >= 1", r and r.get("ok") is True and r.get("sys_requests", 0) >= 1)
    r = call({"op": "dump", "id": "a"}); check("dump a cmds > 0", r and r.get("ok") is True and r.get("cmds", 0) > 0)
    r = call({"op": "eval", "id": "a", "js": "2*(3+4)"}); check("eval arithmetic 14", r and r.get("ok") is True and r.get("value") == "14")
    r = call({"op": "eval", "id": "a", "js": "document.querySelector(\"x\")"}); check("eval unsupported JS errors", r and r.get("ok") is False)
    r = call({"op": "event", "id": "nope", "kind": "click"}); check("unknown app error", r and r.get("ok") is False)
    r = call({"op": "close", "id": "a"}); check("close a", r and r.get("ok"))
    r = call({"op": "close", "id": "b"}); check("close b", r and r.get("ok"))
    r = call({"op": "list"}); check("list empty", r and r.get("ok") and len(r.get("apps", [])) == 0)
    r = call({"op": "ping"}); check("ping after close", r and r.get("ok"))
finally:
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
