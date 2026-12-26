#!/usr/bin/env python3
"""Resident registry e2e: resident app survives daemon restart (headless)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "resident.sock")
resfile = os.path.join(OUT, "resident_test.json")
for p in (sock, resfile):
    try: os.unlink(p)
    except FileNotFoundError: pass
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
def start():
    try: os.unlink(sock)
    except FileNotFoundError: pass
    d = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT, env=dict(os.environ, HN_RESIDENT_FILE=resfile))
    last_err = None
    deadline = time.time() + 15.0
    while time.time() < deadline:
        if d.poll() is not None:
            last_err = f"daemon exited early rc={d.returncode}"
            break
        if os.path.exists(sock):
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.settimeout(2.0)
                s.connect(sock)
                f = s.makefile("rwb", buffering=0)
                f.write(b'{"op":"ping"}\n')
                line = f.readline()
                j = json.loads(line) if line else None
                if j and j.get("pid") == d.pid:
                    s.settimeout(10.0)
                    def call(o, _f=f):
                        _f.write((json.dumps(o) + "\n").encode()); ln = _f.readline(); return json.loads(ln) if ln else None
                    # If resident specs exist on disk, wait until all expected resident ids are spawned & listed.
                    expected_ids = set()
                    if os.path.exists(resfile):
                        try:
                            rdata = json.load(open(resfile)) or {}
                            expected_ids = set(rdata.keys())
                        except Exception: pass
                    w_deadline = time.time() + 15.0
                    while expected_ids and time.time() < w_deadline:
                        lr = call({"op": "list"})
                        have_ids = set(a.get("id") for a in (lr or {}).get("apps", []))
                        if expected_ids.issubset(have_ids):
                            break
                        time.sleep(0.1)
                    return d, s, f, call
                last_err = f"ping pid mismatch or EOF: {line!r}"
                f.close(); s.close()
            except Exception as e:
                last_err = repr(e)
        time.sleep(0.05)
    try: d.kill(); d.wait(timeout=2)
    except Exception: pass
    raise RuntimeError("daemon failed to become ready for pid %s: %s" % (d.pid, last_err))
def stop(d, s, f):
    try: f.close(); s.close()
    except Exception: pass
    d.terminate()
    try: d.wait(timeout=5)
    except Exception:
        d.kill()
        try: d.wait(timeout=2)
        except Exception: pass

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
    # Clean resident registry so subsequent independent daemon tests never auto-restore leftover test apps.
    try:
        data = json.load(open(resfile)) if os.path.exists(resfile) else {}
        for k in ("r", "rw"): data.pop(k, None)
        with open(resfile, "w", encoding="utf-8") as fh: json.dump(data, fh)
    except Exception: pass
    for p in (sock, resfile):
        try: os.unlink(p)
        except Exception: pass
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
