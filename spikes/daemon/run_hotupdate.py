#!/usr/bin/env python3
"""In-place hot-update e2e (ADR-002 Phase 1): same pid, preserved form values, live window ops."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "hotupdate.sock")
try: os.unlink(sock)
except FileNotFoundError: pass
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT)
import atexit as _atexit
def _hn_atexit_guard():
    try:
        if daemon.poll() is None: daemon.kill(); daemon.wait(timeout=2)
    except Exception: pass
_atexit.register(_hn_atexit_guard)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
for _ in range(200):
    try:
        s.connect(sock); break
    except OSError:
        time.sleep(0.05)
else:
    raise RuntimeError("daemon socket connect timeout: " + sock)
f = s.makefile("rwb", buffering=0)
def call(o):
    f.write((json.dumps(o) + "\n").encode()); line = f.readline(); return json.loads(line) if line else None
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)

try:
    for mode, extra in (("headless", {}), ("window", {"window": 1})):
        page1 = ("<!DOCTYPE html><html><head><meta name=\"hn-window\" content=\"420x180\">"
                 "<meta name=\"hn-title\" content=\"hot-v1\"><style>body{font-size:14;background:#101820;color:#fff}"
                 "input{width:200}</style></head><body>"
                 "<div id=\"t1\">version-1</div><input id=\"keep\" name=\"keep\" value=\"init\">"
                 "<input id=\"dropme\" value=\"x\"></body></html>")
        r = call(dict({"op": "open", "id": "hu_" + mode, "html": page1, "w": 420, "h": 180}, **extra))
        app_id = "hu_" + mode
        check(f"{mode}: open initial", r and r.get("ok") is True)
        pid1 = r.get("pid")
        call({"op": "event", "id": app_id, "kind": "click", "target": "keep"})
        time.sleep(0.2)
        rt = call({"op": "event", "id": app_id, "kind": "text", "value": "XY"})
        check(f"{mode}: daemon text event accepted", rt and rt.get("ok") is True)
        time.sleep(0.2)
        r = call({"op": "eval", "id": app_id, "js": "document.getElementById(\"keep\").value"})
        check(f"{mode}: value is initXY before update (got={r})", r and r.get("value") == "initXY")
        page2 = ("<!DOCTYPE html><html><head><meta name=\"hn-window\" content=\"420x180\">"
                 "<meta name=\"hn-title\" content=\"hot-v2\"><style>body{font-size:14;background:#202040;color:#fff}"
                 "input{width:220}</style></head><body>"
                 "<div id=\"t2\">version-2-new</div><input id=\"keep\" name=\"keep\" value=\"default-from-v2\">"
                 "</body></html>")
        r = call({"op": "update", "id": app_id, "html": page2})
        check(f"{mode}: update reports in_place & same pid", r and r.get("ok") and r.get("in_place") is True and r.get("same_process") is True and r.get("pid") == pid1)
        r = call({"op": "text", "id": app_id, "element": "t2"})
        check(f"{mode}: new node text readable after update", r and r.get("text") == "version-2-new")
        r = call({"op": "text", "id": app_id, "element": "t1"})
        check(f"{mode}: removed old node t1 gone from DOM snapshot", r and r.get("ok") is False)
        r = call({"op": "eval", "id": app_id, "js": "document.getElementById(\"keep\").value"})
        check(f"{mode}: user-typed value initXY preserved across in-place update (got={r})", r and r.get("value") == "initXY")
        shot_path = f"{OUT}/hot_{mode}.png"
        r = call({"op": "shot", "id": app_id, "path": shot_path})
        check(f"{mode}: shot works after update (pid unchanged)", r and r.get("ok") is True and os.path.getsize(shot_path) > 0)
        r = call({"op": "close", "id": app_id})
        check(f"{mode}: close after update", r and r.get("ok") is True)
finally:
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
