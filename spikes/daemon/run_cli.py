#!/usr/bin/env python3
"""hn_cli.py subset e2e against daemon.py."""
import hashlib, json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "cli.sock")
try: os.unlink(sock)
except FileNotFoundError: pass
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT)
import atexit as _atexit
def _hn_atexit_guard():
    try:
        if daemon.poll() is None: daemon.kill(); daemon.wait(timeout=2)
    except Exception: pass
_atexit.register(_hn_atexit_guard)
for _ in range(200):
    try:
        _cs = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); _cs.connect(sock); _cs.close(); break
    except OSError:
        time.sleep(0.05)
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
def cli(*args):
    p = subprocess.run([sys.executable, "spikes/daemon/hn_cli.py", "--socket", sock, *args], cwd=ROOT, capture_output=True, text=True)
    try: return p.returncode, json.loads(p.stdout.strip().splitlines()[-1])
    except Exception: return p.returncode, {"_raw": p.stdout, "_err": p.stderr}
try:
    rc, r = cli("ping"); check("cli ping", rc == 0 and r.get("ok") and r.get("apps") == 0)
    p = subprocess.run(["spikes/daemon/hn", "--socket", sock, "ping"], cwd=ROOT, capture_output=True, text=True)
    try: r = json.loads(p.stdout.strip().splitlines()[-1])
    except Exception: r = {}
    check("hn wrapper ping", p.returncode == 0 and r.get("ok") is True)
    rc, r = cli("open", "a", "examples/hx-test-get.html", "--w", "360", "--h", "180"); check("cli open (C99 style id file)", rc == 0 and r.get("ok") and r.get("id") == "a")
    rc, r = cli("open", "nf", "no-such-file.html")
    check("cli open missing path errors clearly", rc != 0 and r.get("ok") is False and "file not found" in (r.get("error") or ""))
    rc, r = cli("update", "a", "no-such-file.html")
    check("cli update missing path errors clearly", rc != 0 and r.get("ok") is False and "file not found" in (r.get("error") or ""))
    rc, r = cli("open", "a/b", "examples/hx-test-get.html")
    check("cli open rejects id with '/'", rc != 0 and r.get("ok") is False and "invalid app id" in (r.get("error") or ""))
    rc, r = cli("open", "../evil", "examples/hx-test-get.html")
    check("cli open rejects path-traversal id", rc != 0 and r.get("ok") is False and "invalid app id" in (r.get("error") or ""))
    rc, r = cli("shot", "a", f"{OUT}/cli_before.png"); check("cli shot before", rc == 0 and r.get("ok"))
    rc, r = cli("event", "a", "click", "--x", "180", "--y", "34"); check("cli event click", rc == 0 and r.get("ok"))
    time.sleep(0.5)
    rc, r = cli("shot", "a", f"{OUT}/cli_after.png"); check("cli shot after", rc == 0 and r.get("ok"))
    b1 = hashlib.sha256(open(f"{OUT}/cli_before.png", "rb").read()).hexdigest()
    b2 = hashlib.sha256(open(f"{OUT}/cli_after.png", "rb").read()).hexdigest()
    check("cli click changed frame", b1 != b2)
    rc, r = cli("text", "a", "out"); check("cli text", rc == 0 and r.get("ok") and "placeholder" not in r.get("text", ""))
    rc, r = cli("dom", "a"); check("cli dom", rc == 0 and r.get("ok") and "div#out" in r.get("dom", ""))
    rc, r = cli("dump", "a"); check("cli dump cmds > 0", rc == 0 and r.get("ok") and r.get("cmds", 0) > 0)
    rc, r = cli("applets"); check("cli applets list", rc == 0 and r.get("ok") and isinstance(r.get("applets"), list))
    rc, r = cli("text", "a", "--element", "out"); check("cli text --element", rc == 0 and r.get("ok") and "placeholder" not in r.get("text", ""))
    rc, r = cli("event", "a", "--kind", "click", "--target", "go"); check("cli event --kind/--target", rc == 0 and r.get("ok"))
    rc, r = cli("update", "a", "examples/hx-test-load.html"); check("cli update path (restart)", rc == 0 and r.get("ok") and r.get("reloaded") is True)
    time.sleep(0.4)
    rc, r = cli("text", "a", "box"); check("cli update loaded new page text", rc == 0 and r.get("ok") and "s" in r.get("text", ""))
    rc, r = cli("list"); check("cli list", rc == 0 and r.get("ok") and len(r.get("apps", [])) == 1)
    # C99 管道: echo html | hn open -
    p = subprocess.run([sys.executable, "spikes/daemon/hn_cli.py", "--socket", sock, "open", "-"],
                       cwd=ROOT, input="<div id=\"o\">stdin-hi</div>", capture_output=True, text=True)
    try: r = json.loads(p.stdout.strip().splitlines()[-1])
    except Exception: r = {"_raw": p.stdout, "_err": p.stderr}
    check("cli open - (stdin html)", p.returncode == 0 and r.get("ok") and r.get("id"))
    sid = r.get("id")
    rc, r = cli("text", sid, "o"); check("stdin app text", rc == 0 and r.get("ok") and r.get("text") == "stdin-hi")
    rc, r = cli("close", sid); check("close stdin app", rc == 0 and r.get("ok"))
    rc, r = cli("close", "a"); check("cli close", rc == 0 and r.get("ok"))
    # C99 风格 --css（非 sidecar）：路径页面 + 额外 CSS
    cssf = f"{OUT}/red.css"
    with open(cssf, "w", encoding="utf-8") as fh: fh.write("body { background: #ff0000; }")
    rc, r = cli("open", "cs", "examples/hx-test-get.html", "--w", "360", "--h", "180", "--css", cssf)
    check("cli open --css (path app)", rc == 0 and r.get("ok"))
    time.sleep(0.5)
    rc, r = cli("shot", "cs", f"{OUT}/cli_css.png"); check("cli shot css app", rc == 0 and r.get("ok"))
    try:
        from PIL import Image
        px = Image.open(f"{OUT}/cli_css.png").convert("RGB").getpixel((5, 5))
        red = px[0] > 200 and px[1] < 60 and px[2] < 60
    except Exception:
        red = False
    check("extra css applied (red background)", red)
    rc, r = cli("close", "cs"); check("cli close css app", rc == 0 and r.get("ok"))
    # applet-remove CLI（若存在临时槽位则删除）
    slot = os.path.expanduser("~/.html-native/applets/cli-tmp.json")
    os.makedirs(os.path.dirname(slot), exist_ok=True)
    with open(slot, "w", encoding="utf-8") as fh: json.dump({"name": "cli-tmp", "w": 100, "h": 100}, fh)
    rc, r = cli("applet-remove", "cli-tmp"); check("cli applet-remove", rc == 0 and r.get("ok") and not os.path.exists(slot))
    rc, r = cli("list"); check("cli list empty", rc == 0 and r.get("ok") and len(r.get("apps", [])) == 0)
finally:
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
