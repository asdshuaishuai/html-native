#!/usr/bin/env python3
"""Form-scoped hx parameter collection e2e (HTMX/HTML semantics):
- submitting a <form> or clicking submit inside it encodes ONLY that form's fields;
- unchecked checkbox and disabled controls are excluded;
- two forms on the same page never leak each other's fields into each other's requests.
"""
import json, os, socket, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_form_scope_e2e"
os.makedirs(TMP, exist_ok=True)

received = []
class H(BaseHTTPRequestHandler):
    def do_GET(self):
        received.append(self.path)
        body = b"<b id='ok'>OK</b>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args): pass

srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()

PAGE = os.path.join(TMP, "multi.html")
open(PAGE, "w", encoding="utf-8").write(f'''<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-net" content="127.0.0.1">
<style>body{{background:#101828;color:#eee;padding:12px}}</style></head><body>
<form id="login" hx-get="http://127.0.0.1:{port}/login" hx-target="#o1">
  <input name="user" value="alice"><input name="pwd" value="s3cr3t">
  <input type="checkbox" name="remember"> <input name="skipme" value="x" disabled>
  <button type="submit" id="login_btn" name="action" value="login">Login</button>
</form>
<div id="o1">L_IDLE</div>
<form id="search" hx-get="http://127.0.0.1:{port}/search" hx-target="#o2">
  <input name="q" value="wasm">
  <button type="submit" id="search_btn">Search</button>
</form>
<div id="o2">S_IDLE</div>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--allow-host", "127.0.0.1", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "640", "--height", "320", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None

try:
    time.sleep(0.45)
    call({"op": "event", "kind": "click", "target": "login_btn"})
    time.sleep(0.5)
    login_reqs = [r for r in received if r.startswith("/login")]
    check("login form sent HTTP request", len(login_reqs) >= 1, received)
    q1 = login_reqs[-1].split("?", 1)[1] if login_reqs and "?" in login_reqs[-1] else ""
    check("login request contains user & pwd", "user=alice" in q1 and "pwd=s3cr3t" in q1, q1)
    check("submitter button name=value appended to form params", "action=login" in q1, q1)
    check("login request does NOT include search field q", "q=" not in q1 and "q=wasm" not in q1, q1)
    check("unchecked checkbox and disabled input excluded from login params", "remember" not in q1 and "skipme" not in q1, q1)

    call({"op": "event", "kind": "click", "target": "search_btn"})
    time.sleep(0.5)
    search_reqs = [r for r in received if r.startswith("/search")]
    q2 = search_reqs[-1].split("?", 1)[1] if search_reqs and "?" in search_reqs[-1] else ""
    check("search form sent HTTP request with q=wasm", len(search_reqs) >= 1 and "q=wasm" in q2, received)
    check("search request does NOT leak login user/pwd fields", "user=" not in q2 and "pwd=" not in q2, q2)
    check("submit button without name adds no empty param", "action=" not in q2, q2)
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()
    srv.shutdown()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
