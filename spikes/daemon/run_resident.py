#!/usr/bin/env python3
"""Resident registry e2e: resident app survives daemon restart (headless)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "resident.sock")
resfile = os.path.join(OUT, "resident.json")
for p in (sock, resfile):
    try: os.unlink(p)
    except FileNotFoundError: pass
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
def start():
    d = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT)
    for _ in range(60):
        if os.path.exists(sock): break
        time.sleep(0.1)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock)
    f = s.makefile("rwb", buffering=0)
    def call(o):
        f.write((json.dumps(o) + "\n").encode()); line = f.readline(); return json.loads(line) if line else None
    return d, s, f, call
def stop(d, s, f):
    try: f.close(); s.close()
    except Exception: pass
    d.terminate()
    try: d.wait(timeout=3)
    except Exception: d.kill()
try:
    d, s, f, call = start()
    r = call({"op": "resident", "id": "r", "file": "examples/hx-test-load.html", "w": 360, "h": 140})
    check("resident create", r and r.get("ok") and r.get("resident") is True)
    r = call({"op": "shot", "id": "r", "path": f"{OUT}/resident_before.png"})
    check("resident shot", r and r.get("ok"))
    stop(d, s, f)
    d, s, f, call = start()
    r = call({"op": "list"})
    check("resident reopened after restart", r and r.get("ok") and any(a.get("id") == "r" for a in r.get("apps", [])))
    r = call({"op": "shot", "id": "r", "path": f"{OUT}/resident_after.png"})
    check("resident shot after restart", r and r.get("ok"))
    r = call({"op": "close", "id": "r"}); check("resident close", r and r.get("ok"))
    # window resident: 重启后重开为 window
    r = call({"op": "resident", "id": "rw", "file": "examples/hx-test-load.html", "w": 320, "h": 140, "window": 1})
    check("resident window create", r and r.get("ok") and r.get("kind") == "window")
    stop(d, s, f)
    d, s, f, call = start()
    r = call({"op": "list"})
    check("window resident reopened after restart", r and r.get("ok") and any(a.get("id") == "rw" and a.get("kind") == "window" for a in r.get("apps", [])))
    r = call({"op": "close", "id": "rw"}); check("window resident close", r and r.get("ok"))
    r = call({"op": "list"}); check("list empty after close", r and r.get("ok") and len(r.get("apps", [])) == 0)
    stop(d, s, f)
finally:
    try: stop(d, s, f)
    except Exception: pass
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
