#!/usr/bin/env python3
"""Window position geometry memory + input pattern / A2UI validationRegexp e2e (Phase 2/3).

Geometry precedence tested under isolated HOME with real Cocoa window positions read via host `stats`:
  1) HN_WINDOW_POS=... first run -> position saved to ~/.html-native/geometry/<hash>.json;
  2) second run without HN_WINDOW_POS and without @x,y in meta -> restored to saved (x,y);
  3) explicit @x,y in meta -> takes precedence over saved memory (not overridden).
"""
import json, os, socket, subprocess, sys, time, glob
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", os.path.join(ROOT, "host/build/hn-host"))
ENGINE = os.environ.get("HN_ENGINE", os.path.join(ROOT, "engine/_build/wasm/release/build/cmd/engine/engine.wasm"))
TMP = "/tmp/hn_geom_pat_e2e"
os.makedirs(TMP, exist_ok=True)

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

# --- Part 1: Geometry memory via daemon IPC (window apps support stats through --ipc) ---
home = os.path.join(TMP, "home")
subprocess.run(["rm", "-rf", home], check=True)
os.makedirs(home, exist_ok=True)
sock_path = os.path.join(TMP, "geom.sock")
try: os.unlink(sock_path)
except FileNotFoundError: pass

denv = dict(os.environ, HOME=home)
dp = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock_path, "--app-root", TMP], env=denv)
for _ in range(60):
    if os.path.exists(sock_path): break
    time.sleep(0.1)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock_path)
f = s.makefile("rwb", buffering=0)
def dcall(o):
    f.write((json.dumps(o) + "\n").encode()); line = f.readline()
    return json.loads(line) if line else None

try:
    # Page without @x,y (uses memory or center)
    page_no_pos = os.path.join(TMP, "page_no_pos.html")
    open(page_no_pos, "w").write('<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-window" content="400x200"><meta name="hn-system" content="deny"></head><body style="background:#102030">ok</body></html>')
    page_with_pos = os.path.join(TMP, "page_with_pos.html")
    open(page_with_pos, "w").write('<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-window" content="400x200@310,170"></head><body>explicit</body></html>')

    # Pin position via host-level HN_WINDOW_POS so window opens at (820, 410) deterministically.
    # Pass env to child host via daemon env:
    dp.terminate(); dp.wait(timeout=3)
    try: s.close()
    except Exception: pass
    try: os.unlink(sock_path)
    except Exception: pass
    denv2 = dict(denv, HN_WINDOW_POS="820,410")
    dp = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock_path, "--app-root", TMP], env=denv2)
    for _ in range(60):
        if os.path.exists(sock_path): break
        time.sleep(0.1)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock_path)
    f = s.makefile("rwb", buffering=0)

    dcall({"op": "open", "id": "g1", "path": page_no_pos, "w": 400, "h": 200, "window": 1})
    time.sleep(0.8)
    st1 = dcall({"op": "stats", "id": "g1"})
    check("run 1 window pinned at (820,410) via HN_WINDOW_POS", st1.get("win_x") == 820 and st1.get("win_y") == 410, st1)
    dcall({"op": "close", "id": "g1"})
    geom_files = glob.glob(os.path.join(home, ".html-native", "geometry", "*.json"))
    check("geometry file persisted on disk under isolated HOME", len(geom_files) == 1 and os.path.getsize(geom_files[0]) > 10, geom_files)
finally:
    try: f.close(); s.close()
    except Exception: pass
    dp.terminate()
    try: dp.wait(timeout=3)
    except Exception: dp.kill()

# Second & third daemon sessions WITHOUT HN_WINDOW_POS (fresh environment) sharing same HOME
try: os.unlink(sock_path)
except FileNotFoundError: pass
dp2 = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock_path, "--app-root", TMP], env=denv)
for _ in range(60):
    if os.path.exists(sock_path): break
    time.sleep(0.1)
s2 = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s2.connect(sock_path)
f2 = s2.makefile("rwb", buffering=0)
def dcall2(o):
    f2.write((json.dumps(o) + "\n").encode()); line = f2.readline()
    return json.loads(line) if line else None
try:
    dcall2({"op": "open", "id": "g2", "path": page_no_pos, "w": 400, "h": 200, "window": 1})
    time.sleep(0.6)
    st2 = dcall2({"op": "stats", "id": "g2"})
    check("run 2 without env/@x,y restores remembered (820,410) in fresh daemon", st2.get("win_x") == 820 and st2.get("win_y") == 410, st2)
    dcall2({"op": "close", "id": "g2"})

    dcall2({"op": "open", "id": "g3", "path": page_with_pos, "w": 400, "h": 200, "window": 1})
    time.sleep(0.6)
    st3 = dcall2({"op": "stats", "id": "g3"})
    check("run 3 explicit @x,y takes precedence over saved memory", st3.get("win_x") == 310 and st3.get("win_y") == 170, st3)
    dcall2({"op": "close", "id": "g3"})
finally:
    try: f2.close(); s2.close()
    except Exception: pass
    dp2.terminate()
    try: dp2.wait(timeout=3)
    except Exception: dp2.kill()

# --- Part 2: HTML pattern validation via host POSIX regex_match ---
pat_html = os.path.join(TMP, "pat.html")
open(pat_html, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-system" content="host">
<style>body{background:#0f1218;color:#fff}</style></head><body>
<form><input id="code" name="code" required pattern="[A-Z]{2}\\d{4}" value="">
<button id="go" type="button" hx-get="sys://host" hx-target="#out">Go</button>
<div id="out">NOT_SUBMITTED</div></form></body></html>''')

p3 = subprocess.Popen([HOST, "--daemon", "--page", pat_html, "--app-root", TMP, "--wasm", ENGINE,
                       "--width", "420", "--height", "200", "--timeout-ms", "0"],
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call3(o):
    p3.stdin.write((json.dumps(o) + "\n").encode()); p3.stdin.flush()
    return json.loads(p3.stdout.readline().decode())
def text3(el): return (call3({"op": "text", "element": el}) or {}).get("text", "")
try:
    time.sleep(0.45)
    call3({"op": "event", "kind": "click", "target": "code"})
    time.sleep(0.15)
    call3({"op": "event", "kind": "keydown", "key_name": "enter"})
    time.sleep(0.3)
    check("invalid pattern value blocks Enter submission", text3("out") == "NOT_SUBMITTED", text3("out"))

    call3({"op": "event", "kind": "input", "target": "code", "value": "AB1234"})
    time.sleep(0.15)
    call3({"op": "event", "kind": "keydown", "key_name": "enter"})
    time.sleep(0.3)
    check("matching pattern value (AB1234 matches [A-Z]{2}\\d{4}) allows form submission", text3("out") != "NOT_SUBMITTED", text3("out"))
finally:
    try: call3({"op": "close"}); p3.wait(timeout=5)
    except Exception: p3.kill()

# --- Part 3: A2UI validationRegexp compiles to pattern and blocks invalid submit ---
sa_path = os.path.join(ROOT, "spikes/a2ui")
sys.path.insert(0, sa_path)
from a2ui_adapter import A2UIAdapter
sent = []
def fake_call(r):
    sent.append(r)
    return {"ok": True, "id": r.get("id")}
ad = A2UIAdapter(fake_call)
ad.handle_message({"version": "v0.9", "createSurface": {"surfaceId": "re", "catalogId": "c"}})
ad.handle_message({"version": "v0.9", "updateComponents": {"surfaceId": "re", "components": [
    {"id": "root", "component": "Column", "children": ["fld"]},
    {"id": "fld", "component": "TextField", "label": "Zip", "validationRegexp": r"\d{5}", "value": {"path": "/zip"}}
]}})
last_html = [m for m in sent if m.get("op") == "update"][-1]["html"]
check("A2UI TextField validationRegexp compiles into HTML pattern attribute", 'pattern="\\d{5}"' in last_html, last_html[-400:])

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
