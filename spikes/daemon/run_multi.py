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
    r = call({"op": "shot", "id": "a", "path": f"{OUT}/multi_a_after.png"})
    check("shot a after", r and r.get("ok"))
    b1 = hashlib.sha256(open(f"{OUT}/multi_a_before.png", "rb").read()).hexdigest()
    b2 = hashlib.sha256(open(f"{OUT}/multi_a_after.png", "rb").read()).hexdigest()
    check("a frame changed after click (hx)", b1 != b2)
    r = call({"op": "shot", "id": "b", "path": f"{OUT}/multi_b.png"})
    check("shot b", r and r.get("ok") and os.path.exists(f"{OUT}/multi_b.png"))
    r = call({"op": "text", "id": "a", "element": "out"}); check("text unsupported error", r and r.get("ok") is False)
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
