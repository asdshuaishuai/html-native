#!/usr/bin/env python3
"""Minimal .hnapp capsule persist/restore e2e (M3 subset)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "capsule.sock")
cap = os.path.join(OUT, "test.hnapp")
for p in (sock, cap):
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
    store_path = os.path.expanduser("~/.html-native/store/default.json")
    old_store = None
    try:
        old_store = open(store_path, encoding="utf-8").read()
    except Exception:
        pass
    os.makedirs(os.path.dirname(store_path), exist_ok=True)
    with open(store_path, "w", encoding="utf-8") as fh: json.dump({"capsule_k": "kv-value"}, fh)
    r = call({"op": "open", "id": "cap", "html": "<div id=\"o\">capsule-hi</div>", "css": "#o { color: #fff; }", "w": 320, "h": 140})
    check("open inline app", r and r.get("ok"))
    r = call({"op": "persist", "id": "cap", "path": cap, "instructions": "capsule test"})
    check("persist ok", r and r.get("ok") and os.path.getsize(cap) > 0)
    try:
        data = json.load(open(cap, encoding="utf-8"))
        check("capsule has formatVersion/createdAt/source", data.get("formatVersion") == 2 and isinstance(data.get("createdAt"), int) and data.get("source") == "wasm-daemon")
        check("capsule has html/css/instructions/kv", data.get("html") and "capsule-hi" in data["html"] and data.get("css") and data.get("instructions") == "capsule test" and data.get("kv", {}).get("capsule_k") == "kv-value")
        caps = data.get("capabilities", {})
        check("capsule has capabilities/history", any(i.get("id") == "o" for i in caps.get("ids", [])) and any(h.get("op") == "open" for h in data.get("history", [])))
    except Exception:
        check("capsule has html/css/instructions", False)
    r = call({"op": "close", "id": "cap"}); check("close original", r and r.get("ok"))
    try: os.unlink(store_path)
    except FileNotFoundError: pass
    r = call({"op": "restore", "path": cap}); check("restore ok", r and r.get("ok") and r.get("restored") is True)
    try:
        restored_kv = json.load(open(store_path, encoding="utf-8"))
    except Exception:
        restored_kv = {}
    check("restore restores KV", restored_kv.get("capsule_k") == "kv-value")
    rid = r.get("id")
    r = call({"op": "text", "id": rid, "element": "o"}); check("restored text", r and r.get("ok") and r.get("text") == "capsule-hi")
    r = call({"op": "shot", "id": rid, "path": f"{OUT}/capsule_restored.png"}); check("restored shot", r and r.get("ok"))
    r = call({"op": "close", "id": rid}); check("close restored", r and r.get("ok"))
    # window capsule → restore as window
    r = call({"op": "open", "id": "wcap", "html": "<div id=\"o\">win-capsule</div>", "w": 320, "h": 140, "window": 1})
    check("open window app", r and r.get("ok") and r.get("kind") == "window")
    r = call({"op": "persist", "id": "wcap", "path": cap})
    check("persist window capsule", r and r.get("ok"))
    r = call({"op": "close", "id": "wcap"}); check("close window app", r and r.get("ok"))
    r = call({"op": "restore", "path": cap}); check("restore window capsule", r and r.get("ok") and r.get("kind") == "window")
    wid = r.get("id")
    r = call({"op": "list"}); check("restored window in list", r and r.get("ok") and any(a.get("id") == wid and a.get("kind") == "window" for a in r.get("apps", [])))
    r = call({"op": "close", "id": wid}); check("close restored window", r and r.get("ok"))
    # applet 槽位随胶囊保存/还原
    r = call({"op": "open", "id": "acap", "html": '<meta name="hn-applet" content="capclock"><div id="o">clock</div>', "w": 260, "h": 130, "x": 12, "y": 34})
    check("open applet for capsule", r and r.get("ok") and r.get("applet") == "capclock")
    r = call({"op": "persist", "id": "acap", "path": cap}); check("persist applet capsule", r and r.get("ok"))
    data = json.load(open(cap, encoding="utf-8"))
    check("capsule contains applet geometry", data.get("applet", {}).get("name") == "capclock" and data.get("applet", {}).get("x") == 12 and data.get("applet", {}).get("y") == 34)
    r = call({"op": "close", "id": "acap"}); check("close applet", r and r.get("ok"))
    r = call({"op": "applet-remove", "name": "capclock"}); check("remove applet slot", r and r.get("ok"))
    r = call({"op": "restore", "path": cap}); check("restore applet capsule", r and r.get("ok"))
    r = call({"op": "applets"}); check("applet slot restored", r and r.get("ok") and any(a.get("name") == "capclock" and a.get("x") == 12 for a in r.get("applets", [])))
    rid = r and call({"op": "list"})
    for a in (rid or {}).get("apps", []):
        call({"op": "close", "id": a.get("id")})
    try: os.unlink(os.path.expanduser("~/.html-native/applets/capclock.json"))
    except Exception: pass
finally:
    try:
        if old_store is not None:
            with open(store_path, "w", encoding="utf-8") as fh: fh.write(old_store)
    except Exception:
        pass
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
