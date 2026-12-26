#!/usr/bin/env python3
"""Daemon token auth + multi-client e2e."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "auth.sock")
try: os.unlink(sock)
except FileNotFoundError: pass
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples", "--token", "s3cret"], cwd=ROOT)
import atexit as _atexit
def _hn_atexit_guard():
    try:
        if daemon.poll() is None: daemon.kill(); daemon.wait(timeout=2)
    except Exception: pass
_atexit.register(_hn_atexit_guard)
for _ in range(60):
    if os.path.exists(sock): break
    time.sleep(0.1)
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
def conn():
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock)
    return s, s.makefile("rwb", buffering=0)
def call(f, obj):
    f.write((json.dumps(obj) + "\n").encode()); line = f.readline(); return json.loads(line) if line else None
try:
    s1, f1 = conn(); s2, f2 = conn()
    r = call(f1, {"op": "ping"}); check("ping without token allowed", r and r.get("ok"))
    r = call(f1, {"op": "list"}); check("list without token unauthorized", r and r.get("ok") is False and "unauthorized" in r.get("error", ""))
    r = call(f1, {"op": "open", "id": "a", "path": "examples/hx-test-get.html", "w": 360, "h": 180, "token": "wrong"})
    check("open wrong token unauthorized", r and r.get("ok") is False and "unauthorized" in r.get("error", ""))
    r = call(f1, {"op": "open", "id": "a", "path": "examples/hx-test-get.html", "w": 360, "h": 180, "token": "s3cret"})
    check("open with token ok", r and r.get("ok") and r.get("id") == "a")
    r = call(f2, {"op": "list", "token": "s3cret"})
    check("second client sees app (multi-client)", r and r.get("ok") and any(a.get("id") == "a" for a in r.get("apps", [])))
    r = call(f2, {"op": "shot", "id": "a", "path": f"{OUT}/auth_shot.png", "token": "s3cret"})
    check("second client shot ok", r and r.get("ok"))
    r = call(f1, {"op": "close", "id": "a", "token": "s3cret"}); check("close with token", r and r.get("ok"))
    r = call(f2, {"op": "list", "token": "s3cret"}); check("list empty", r and r.get("ok") and len(r.get("apps", [])) == 0)
    try: f1.close(); s1.close(); f2.close(); s2.close()
    except Exception: pass
finally:
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
