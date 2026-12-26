#!/usr/bin/env python3
"""Capsule HMAC signing/verification e2e."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "sign.sock"); cap = os.path.join(OUT, "signed.hnapp")
for p in (sock, cap):
    try: os.unlink(p)
    except FileNotFoundError: pass
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples", "--capsule-key", "s3cret"], cwd=ROOT)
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
    r = call({"op": "open", "id": "sg", "html": "<div id=\"o\">signed-hi</div>", "w": 320, "h": 140}); check("open", r and r.get("ok"))
    r = call({"op": "persist", "id": "sg", "path": cap}); check("persist signed", r and r.get("ok"))
    data = json.load(open(cap, encoding="utf-8"))
    check("capsule has sig", isinstance(data.get("sig"), str) and len(data["sig"]) == 64)
    r = call({"op": "close", "id": "sg"}); check("close", r and r.get("ok"))
    r = call({"op": "restore", "path": cap}); check("restore signed ok", r and r.get("ok") and r.get("restored") is True)
    rid = r.get("id"); r = call({"op": "close", "id": rid}); check("close restored", r and r.get("ok"))
    # tamper html → signature must fail
    data["html"] = "<div id=\"o\">tampered</div>"
    with open(cap, "w", encoding="utf-8") as fh: json.dump(data, fh)
    r = call({"op": "restore", "path": cap}); check("tampered capsule rejected", r and r.get("ok") is False and "bad signature" in r.get("error", ""))
    # remove sig → missing signature
    data.pop("sig", None)
    with open(cap, "w", encoding="utf-8") as fh: json.dump(data, fh)
    r = call({"op": "restore", "path": cap}); check("unsigned capsule rejected", r and r.get("ok") is False and "missing signature" in r.get("error", ""))
finally:
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
