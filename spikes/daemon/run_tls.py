#!/usr/bin/env python3
"""Daemon encrypted Unix socket (TLS) e2e."""
import json, os, socket, ssl, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"; os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "tls.sock"); cert = os.path.join(OUT, "tls_cert.pem"); key = os.path.join(OUT, "tls_key.pem")
for p in (sock, cert, key):
    try: os.unlink(p)
    except FileNotFoundError: pass
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert,
                "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost"],
               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples", "--tls-cert", cert, "--tls-key", key], cwd=ROOT)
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
    # 明文连接应失败（服务端 TLS 握手失败/关闭）。OpenSSL 可能先回一个 TLS alert 二进制记录，
    # 是否读到取决于平台/时序（Linux 能读到，macOS 常为空），所以断言"不返回 JSON"而非"零字节"。
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(1.5); s.connect(sock)
    try:
        s.sendall(b'{"op":"ping"}\n'); line = s.recv(1024)
    except Exception:
        line = b""
    s.close()
    try:
        json.loads(line.decode("utf-8", "replace")); got_json = True
    except Exception:
        got_json = False
    check("plaintext client gets no JSON", not got_json)
    rc, r = cli("--tls-insecure", "ping"); check("TLS insecure ping", rc == 0 and r.get("ok"))
    rc, r = cli("--tls-ca", cert, "ping"); check("TLS CA-verified ping", rc == 0 and r.get("ok"))
    rc, r = cli("--tls-insecure", "open", "t", "examples/hx-test-get.html"); check("TLS open", rc == 0 and r.get("ok"))
    rc, r = cli("--tls-insecure", "text", "t", "out"); check("TLS text", rc == 0 and r.get("ok") and "placeholder" in r.get("text", ""))
    rc, r = cli("--tls-insecure", "close", "t"); check("TLS close", rc == 0 and r.get("ok"))
finally:
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
