#!/usr/bin/env python3
"""Daemon window app spawn e2e (real Cocoa window; headless-only ops reject)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "window.sock")
try: os.unlink(sock)
except FileNotFoundError: pass
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT)
for _ in range(60):
    if os.path.exists(sock): break
    time.sleep(0.1)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock)
f = s.makefile("rwb", buffering=0)
def call(o):
    f.write((json.dumps(o) + "\n").encode()); line = f.readline(); return json.loads(line) if line else None
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
try:
    r = call({"op": "open", "id": "w", "path": "examples/hx-test-get.html", "w": 360, "h": 180, "window": 1})
    check("open window", r and r.get("ok") and r.get("kind") == "window" and r.get("pid", 0) > 0)
    r = call({"op": "list"}); check("list kind window", r and r.get("ok") and any(a.get("id") == "w" and a.get("kind") == "window" for a in r.get("apps", [])))
    r = call({"op": "shot", "id": "w", "path": f"{OUT}/w.png"}); check("window shot unsupported", r and r.get("ok") is False and "window" in r.get("error", ""))
    r = call({"op": "text", "id": "w", "element": "out"}); check("window text unsupported", r and r.get("ok") is False)
    r = call({"op": "event", "id": "w", "kind": "click", "target": "go"}); check("window event unsupported", r and r.get("ok") is False)
    # inline html window + update（重启式）
    r = call({"op": "open", "id": "wi", "html": "<div id=\"o\">old-win</div>", "w": 320, "h": 140, "window": 1})
    check("open inline window", r and r.get("ok") and r.get("kind") == "window")
    pid1 = r.get("pid")
    r = call({"op": "update", "id": "wi", "html": "<div id=\"o\">new-win</div>"})
    check("update window (restart)", r and r.get("ok") and r.get("reloaded") is True and r.get("window") is True)
    check("window pid changed after update", r and r.get("pid") and r.get("pid") != pid1)
    r = call({"op": "close", "id": "wi"}); check("close inline window", r and r.get("ok"))
    r = call({"op": "close", "id": "w"}); check("close window", r and r.get("ok"))
    r = call({"op": "list"}); check("list empty", r and r.get("ok") and len(r.get("apps", [])) == 0)
finally:
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
