#!/usr/bin/env python3
"""Peer credential + socket permission checks (macOS getpeereid / Linux SO_PEERCRED)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "peer.sock")
try: os.unlink(sock)
except FileNotFoundError: pass
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
def start(*extra):
    d = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples", *extra], cwd=ROOT)
    for _ in range(60):
        if os.path.exists(sock): break
        time.sleep(0.1)
    return d
def stop(d):
    d.terminate()
    try: d.wait(timeout=3)
    except Exception: d.kill()
def try_ping():
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(1.0); s.connect(sock)
        s.sendall(b'{"op":"ping"}\n')
        line = s.recv(4096)
        s.close()
        return json.loads(line.decode()) if line else None
    except Exception:
        return None
try:
    d = start("--same-uid")
    check("socket mode 0600", (os.stat(sock).st_mode & 0o777) == 0o600)
    r = try_ping(); check("same-uid peer accepted", r and r.get("ok") is True)
    stop(d)
    uid = os.getuid()
    if uid != 0:
        d = start("--peer-uid", "0")
        r = try_ping(); check("wrong peer uid rejected (connection closed)", r is None)
        stop(d)
    else:
        PASS += 1; print("  ok   wrong peer uid check skipped (running as root)")
finally:
    try: stop(d)
    except Exception: pass
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
