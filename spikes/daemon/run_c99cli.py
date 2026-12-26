#!/usr/bin/env python3
"""C99 `dist/hn` binary against our wasm daemon (protocol compatibility).

Uses an isolated HOME so the C99 CLI's fixed default socket path
(~/.html-native/hn-daemon.sock) points at our daemon.
"""
import json, os, socket, shutil, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
# dist/ is gitignored: build the C CLI from tracked source tools/hn_cli.c when no binary is provided.
CLI_BIN = os.environ.get("HN_C99_CLI") or os.path.join(ROOT, "dist", "hn")
if not os.path.exists(CLI_BIN):
    CLI_BIN = os.path.join("/tmp", "hn_c99_cli_compat")
    subprocess.run(["cc", "-O2", "tools/hn_cli.c", "-o", CLI_BIN], cwd=ROOT, check=True)
OUT = "/tmp/hn_c99home"
shutil.rmtree(OUT, ignore_errors=True)
os.makedirs(os.path.join(OUT, ".html-native"), exist_ok=True)
sock = os.path.join(OUT, ".html-native", "hn-daemon.sock")
env = dict(os.environ, HOME=os.path.abspath(OUT))
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT, env=env)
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
def hn(*args):
    p = subprocess.run([CLI_BIN, *args], cwd=ROOT, env=env, capture_output=True, text=True)
    return p.returncode, p.stdout.strip()
try:
    rc, out = hn("ping"); check("C99 hn ping", rc == 0 and '"ok":true' in out)
    rc, out = hn("open", "c", "examples/hx-test-get.html", "--headless", "1"); check("C99 hn open", rc == 0 and "已打开: c" in out)
    rc, out = hn("list"); check("C99 hn list", rc == 0 and "1 个应用" in out and '"id":"c"' in out)
    rc, out = hn("text", "c", "--element", "out"); check("C99 hn text (before)", rc == 0 and "placeholder" in out)
    rc, out = hn("event", "c", "--kind", "click", "--target", "go"); check("C99 hn event click", rc == 0 and '"ok":true' in out)
    time.sleep(0.5)
    rc, out = hn("text", "c", "--element", "out"); check("C99 hn text (after hx swap)", rc == 0 and out and "placeholder" not in out)
    rc, out = hn("shot", "c", "spikes/daemon/out/c99_shot.png"); check("C99 hn shot", rc == 0 and "已输出截图" in out)
    # C99 update: html+path → 重启后文本更新
    up = os.path.join("/tmp", "hn_c99_update.html")
    with open(up, "w", encoding="utf-8") as fh: fh.write('<div id="o">c99-updated</div>')
    rc, out = hn("update", "c", up); check("C99 hn update", rc == 0 and "已热更新" in out)
    time.sleep(0.4)
    rc, out = hn("text", "c", "--element", "o"); check("C99 hn update applied", rc == 0 and out == "c99-updated")
    rc, out = hn("dump", "c"); check("C99 hn dump cmds>0", rc == 0 and out.startswith("cmds=") and int(out.split("=")[1] or 0) > 0)
    rc, out = hn("close", "c"); check("C99 hn close", rc == 0 and '"ok":true' in out)
    rc, out = hn("list"); check("C99 hn list empty", rc == 0 and "无运行中的应用" in out)
    # C99 --window: daemon 打开真窗
    rc, out = hn("open", "w", "examples/hx-test-get.html", "--window"); check("C99 hn open --window", rc == 0 and "已打开: w" in out)
    rc, out = hn("list"); check("C99 hn list window", rc == 0 and '"kind":"window"' in out)
    rc, out = hn("close", "w"); check("C99 hn close window", rc == 0 and '"ok":true' in out)
finally:
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
    shutil.rmtree(OUT, ignore_errors=True)
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
