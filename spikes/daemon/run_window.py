#!/usr/bin/env python3
"""Daemon window app spawn e2e (real Cocoa window + IPC text/shot/event + in-place update)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "window.sock")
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
    r = call({"op": "open", "id": "w", "path": "examples/hx-test-get.html", "w": 360, "h": 180, "window": 1})
    check("open window", r and r.get("ok") and r.get("kind") == "window" and r.get("pid", 0) > 0)
    r = call({"op": "list"}); check("list kind window", r and r.get("ok") and any(a.get("id") == "w" and a.get("kind") == "window" for a in r.get("apps", [])))
    r = call({"op": "shot", "id": "w", "path": f"{OUT}/w.png"}); check("window shot supported", r and r.get("ok") is True and os.path.getsize(f"{OUT}/w.png") > 0)
    r = call({"op": "text", "id": "w", "element": "out"}); check("window text supported", r and r.get("ok") is True)
    r = call({"op": "event", "id": "w", "kind": "click", "target": "go"}); check("window event click accepted", r and r.get("ok") is True)
    time.sleep(0.4)
    r = call({"op": "text", "id": "w", "element": "out"}); check("window click updated out via hx", r and r.get("ok") and r.get("text") and "placeholder" not in r.get("text"))
    # inline html window + 同进程热更新（pid 不变）
    r = call({"op": "open", "id": "wi", "html": "<div id=\"o\">old-win</div>", "w": 320, "h": 140, "window": 1})
    check("open inline window", r and r.get("ok") and r.get("kind") == "window")
    pid1 = r.get("pid")
    r = call({"op": "update", "id": "wi", "html": "<div id=\"o\">new-win</div>"})
    check("update window in-place", r and r.get("ok") and r.get("reloaded") is True and r.get("window") is True)
    check("window pid preserved after update", r and r.get("pid") == pid1)
    r = call({"op": "text", "id": "wi", "element": "o"}); check("window text after update = new-win", r and r.get("text") == "new-win")
    r = call({"op": "close", "id": "wi"}); check("close inline window", r and r.get("ok"))
    # 外部文件修改 → watcher 同进程热重载（pid 不变且文本更新）
    wp = os.path.join(OUT, "apps", "wf.html")
    os.makedirs(os.path.dirname(wp), exist_ok=True)
    with open(wp, "w", encoding="utf-8") as fh:
        fh.write("<div id=\"o\">watch-old</div>")
    r = call({"op": "open", "id": "wf", "path": wp, "w": 320, "h": 140, "window": 1})
    check("open watch window", r and r.get("ok"))
    pid_w = r.get("pid")
    time.sleep(0.5)
    with open(wp, "w", encoding="utf-8") as fh:
        fh.write("<div id=\"o\">watch-new</div>")
    txt_w = None
    for _ in range(20):
        time.sleep(0.2)
        rr = call({"op": "text", "id": "wf", "element": "o"})
        if rr and rr.get("text") == "watch-new":
            txt_w = rr.get("text")
            break
    ll = call({"op": "list"})
    pid2 = next((a.get("pid") for a in (ll or {}).get("apps", []) if a.get("id") == "wf"), None)
    check("external file change reloads window in-place (text updated, pid unchanged)", txt_w == "watch-new" and pid2 == pid_w)
    r = call({"op": "close", "id": "wf"}); check("close watch window", r and r.get("ok"))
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
