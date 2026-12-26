#!/usr/bin/env python3
"""Applet slot registry e2e (hn-applet meta -> ~/.html-native/applets/<name>.json)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "applet.sock")
slot = os.path.expanduser("~/.html-native/applets/clock.json")
old = None
try: old = open(slot, encoding="utf-8").read()
except Exception: pass
for p in (sock, slot):
    try: os.unlink(p)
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
    r = call({"op": "applets"}); check("applets empty initially", r and r.get("ok") and r.get("applets") == [])
    html = '<meta name="hn-applet" content="clock"><div id="o">clock</div>'
    r = call({"op": "open", "id": "clk", "html": html, "w": 320, "h": 140})
    check("open applet app", r and r.get("ok") and r.get("applet") == "clock")
    check("slot file written", os.path.exists(slot))
    try:
        sd = json.load(open(slot, encoding="utf-8"))
        check("slot has C99 fields appId/lastSeen", sd.get("appId") == "clk" and bool(sd.get("lastSeen")))
    except Exception:
        check("slot has C99 fields appId/lastSeen", False)
    r = call({"op": "applets"}); check("applets lists clock", r and r.get("ok") and any(a.get("name") == "clock" and a.get("id") == "clk" for a in r.get("applets", [])))
    r = call({"op": "close", "id": "clk"}); check("close applet", r and r.get("ok"))
    r = call({"op": "applets"}); check("slot persists after close", r and r.get("ok") and any(a.get("name") == "clock" for a in r.get("applets", [])))
    # 重新打开同 applet 页面（未显式给 w/h/x/y）→ 槽位几何恢复
    r = call({"op": "open", "id": "clk2", "html": html})
    check("reopen applet restores slot geometry", r and r.get("ok") and r.get("w") == 320 and r.get("h") == 140 and r.get("applet") == "clock")
    r = call({"op": "close", "id": "clk2"}); check("close reopened applet", r and r.get("ok"))
    r = call({"op": "open", "id": "clkw", "html": html, "w": 300, "h": 120, "window": 1})
    check("open window applet", r and r.get("ok") and r.get("kind") == "window" and r.get("applet") == "clock")
    try:
        sd = json.load(open(slot, encoding="utf-8"))
        check("window applet slot kind window", sd.get("kind") == "window" and sd.get("appId") == "clkw")
    except Exception:
        check("window applet slot kind window", False)
    r = call({"op": "close", "id": "clkw"}); check("close window applet", r and r.get("ok"))
    r = call({"op": "applet-remove", "name": "clock"}); check("applet-remove ok", r and r.get("ok") and r.get("removed") == "clock")
    check("slot file removed", not os.path.exists(slot))
    r = call({"op": "applets"}); check("applets empty after remove", r and r.get("ok") and r.get("applets") == [])
    r = call({"op": "applet-remove", "name": "clock"}); check("applet-remove unknown errors", r and r.get("ok") is False)
finally:
    try:
        if old is not None:
            os.makedirs(os.path.dirname(slot), exist_ok=True)
            with open(slot, "w", encoding="utf-8") as fh: fh.write(old)
        elif os.path.exists(slot):
            os.unlink(slot)
    except Exception: pass
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
