#!/usr/bin/env python3
"""hn-surface=popup|layer nonactivating NSPanel window verification via daemon socket."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
TMP = "/tmp/hn_popup_surface_e2e"
os.makedirs(TMP, exist_ok=True)
sock = os.path.join(TMP, "d.sock")
try: os.unlink(sock)
except FileNotFoundError: pass

for surf in ("popup", "layer"):
    open(os.path.join(TMP, f"{surf}.html"), "w", encoding="utf-8").write(
        f'<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-title" content="popup-{surf}">'
        f'<meta name="hn-surface" content="{surf}"><meta name="hn-window" content="320x160@880,500">'
        f'</head><body style="background:#182030;color:#fff;padding:16px">'
        f'<div id="t">PANEL_{surf.upper()}</div><div id="b" hx-get="http://127.0.0.1:1/nope" hx-target="#t">btn</div></body></html>'.replace(
            'hx-get="http://127.0.0.1:1/nope"', 'data-k="1"'))

open(os.path.join(TMP, "normal.html"), "w", encoding="utf-8").write(
    '<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-title" content="normal-win"><meta name="hn-window" content="320x160@880,500">'
    '</head><body><div id="t">NORMAL</div></body></html>')

dp = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", TMP])
for _ in range(60):
    if os.path.exists(sock): break
    time.sleep(0.1)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock)
f = s.makefile("rwb", buffering=0)
def call(o):
    f.write((json.dumps(o) + "\n").encode()); line = f.readline()
    return json.loads(line) if line else None

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def child_stderr(pid):
    p = os.path.join(ROOT, "spikes/daemon/out/apps", f"win_{pid}.log")
    for cand in glob_logs():
        if str(pid) in cand:
            try: return open(cand, encoding="utf-8", errors="replace").read()
            except Exception: pass
    return ""

def glob_logs():
    import glob
    return sorted(glob.glob(os.path.join(ROOT, "spikes/daemon/out", "**", "*.log"), recursive=True), key=os.path.getmtime, reverse=True)

try:
    for surf in ("popup", "layer"):
        r = call({"op": "open", "id": surf, "path": os.path.join(TMP, f"{surf}.html"), "w": 320, "h": 160, "window": 1})
        check(f"open {surf} window ok with pid", r and r.get("ok") and r.get("pid"), r)
        pid = r.get("pid") if r else 0
        time.sleep(0.4)
        tx = call({"op": "text", "id": surf, "element": "t"})
        check(f"{surf} NSPanel renders expected DOM text", tx and tx.get("text") == f"PANEL_{surf.upper()}", tx)
        shot = os.path.join(TMP, f"{surf}.png")
        sh = call({"op": "shot", "id": surf, "path": shot})
        check(f"{surf} NSPanel shot PNG written", sh and sh.get("ok") and os.path.getsize(shot) > 500, sh)
        cl = call({"op": "close", "id": surf})
        check(f"{surf} close clean", cl and cl.get("ok"), cl)
        time.sleep(0.2)

    rn = call({"op": "open", "id": "norm", "path": os.path.join(TMP, "normal.html"), "w": 320, "h": 160, "window": 1})
    time.sleep(0.3)
    tx = call({"op": "text", "id": "norm", "element": "t"})
    check("normal window (no hn-surface) renders text", tx and tx.get("text") == "NORMAL", tx)
    call({"op": "close", "id": "norm"})

    # Direct host-level assertion that NSPanel (not NSWindow) was instantiated for popup/layer only
    import time as _t
    for label, path, expect_panel in [
        ("popup direct host", os.path.join(TMP, "popup.html"), True),
        ("layer direct host", os.path.join(TMP, "layer.html"), True),
        ("normal direct host", os.path.join(TMP, "normal.html"), False),
    ]:
        ev = os.path.join(TMP, "q.events")
        open(ev, "w").write("wait 400\nclose\n")
        p = subprocess.run([os.path.join(ROOT, "host/build/hn-host"), "--page", path, "--app-root", TMP,
                            "--wasm", os.path.join(ROOT, "engine/_build/wasm/release/build/cmd/engine/engine.wasm"),
                            "--window", "--events", ev, "--out", os.path.join(TMP, label.split()[0] + "_direct.png")],
                           capture_output=True, text=True, timeout=20)
        has_log = "created nonactivating NSPanel surface" in p.stderr
        check(f"{label} NSPanel instantiated={expect_panel}", p.returncode == 0 and has_log == expect_panel, (p.returncode, has_log))
finally:
    try: f.close(); s.close()
    except Exception: pass
    dp.terminate()
    try: dp.wait(timeout=3)
    except Exception: dp.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
