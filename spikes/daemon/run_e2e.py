#!/usr/bin/env python3
"""M3 daemon JSON-lines subset e2e (headless single page): ping/event/shot/close."""
import hashlib, json, os, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/daemon/out"
os.makedirs(OUT, exist_ok=True)
host = os.environ.get("HN_HOST", "host/build/hn-host")
engine = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
cmd = [host, "--daemon", "--page", "examples/hx-test-get.html", "--app-root", "examples",
       "--wasm", engine, "--width", "360", "--height", "180", "--timeout-ms", "0"]
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
def send(obj):
    p.stdin.write(json.dumps(obj) + "\n"); p.stdin.flush()
def recv():
    line = p.stdout.readline()
    if not line: return None
    try: return json.loads(line)
    except Exception: return {"_raw": line.strip()}
try:
    time.sleep(0.6)
    send({"op": "ping"}); r = recv()
    check("ping ok", r and r.get("ok") is True and r.get("w") == 360 and r.get("h") == 180)
    send({"op": "shot", "path": f"{OUT}/before.png"}); r = recv()
    check("shot before ok", r and r.get("ok") is True and os.path.exists(f"{OUT}/before.png"))
    send({"op": "event", "kind": "click", "x": 180, "y": 34}); r = recv()
    check("event click accepted", r and r.get("ok") is True)
    time.sleep(0.5)
    send({"op": "shot", "path": f"{OUT}/after.png"}); r = recv()
    check("shot after ok", r and r.get("ok") is True and os.path.exists(f"{OUT}/after.png"))
    b = hashlib.sha256(open(f"{OUT}/before.png", "rb").read()).hexdigest()
    a = hashlib.sha256(open(f"{OUT}/after.png", "rb").read()).hexdigest()
    check("frame changed after click (hx swap)", a != b)
    send({"op": "text", "id": "a", "element": "out"}); r = recv()
    check("text op returns swapped DOM text", r and r.get("ok") is True and r.get("text") and "placeholder" not in r.get("text", ""))
    send({"op": "dom", "id": "a"}); r = recv()
    check("dom op returns outline", r and r.get("ok") is True and "div#out" in r.get("dom", ""))
    send({"op": "event", "kind": "click", "target": "go"}); r = recv()
    check("event target-id click accepted", r and r.get("ok") is True)
    time.sleep(0.4)
    send({"op": "stats"}); r = recv()
    check("stats sys_requests >= 1", r and r.get("ok") is True and r.get("sys_requests", 0) >= 1)
    send({"op": "dump"}); r = recv()
    check("dump cmds > 0", r and r.get("ok") is True and r.get("cmds", 0) > 0)
    send({"op": "applets"}); r = recv()
    check("applets empty list", r and r.get("ok") is True and r.get("applets") == [])
    send({"op": "eval", "js": "1+1"}); r = recv()
    check("eval arithmetic 1+1 -> 2", r and r.get("ok") is True and r.get("value") == "2")
    send({"op": "eval", "js": "\"a\"+\"b\""}); r = recv()
    check("eval string concat -> ab", r and r.get("ok") is True and r.get("value") == "ab")
    send({"op": "eval", "js": "1<2"}); r = recv()
    check("eval comparison 1<2 -> true", r and r.get("ok") is True and r.get("value") == "true")
    send({"op": "eval", "js": "document.title"}); r = recv()
    check("eval document.title", r and r.get("ok") is True and "hx-get" in r.get("value", ""))
    send({"op": "eval", "js": "document.body.textContent"}); r = recv()
    check("eval document.body.textContent", r and r.get("ok") is True and len(r.get("value", "")) > 0)
    send({"op": "eval", "js": "document.getElementById(\"out\").textContent"}); r = recv()
    check("eval getElementById().textContent", r and r.get("ok") is True and r.get("value") and "placeholder" not in r.get("value", ""))
    send({"op": "eval", "js": "document.getElementById(\"q\").value"}); r = recv()
    check("eval getElementById().value", r and r.get("ok") is True and r.get("value") == "hello-eval")
    send({"op": "eval", "js": "document.getElementById(\"q\").textContent"}); r = recv()
    check("eval input textContent empty", r and r.get("ok") is True and r.get("value") == "")
    send({"op": "eval", "js": "document.querySelector(\"x\")"}); r = recv()
    check("eval unsupported JS expression errors", r and r.get("ok") is False and "error" in r)
    send({"op": "close"}); r = recv()
    check("close ok", r and r.get("ok") is True)
    p.wait(timeout=3)
    check("process exits 0", p.returncode == 0)
finally:
    try: p.kill()
    except Exception: pass
err = p.stderr.read() if p.stderr else ""
check("hx GET sys://host logged", "hx: GET sys://host" in err and "ok=true" in err)
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
