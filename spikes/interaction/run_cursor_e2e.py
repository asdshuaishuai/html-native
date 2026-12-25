#!/usr/bin/env python3
"""Unicode codepoint cursor editing + JSON \\uXXXX decoding e2e (ADR-002 Phase 1)."""
import json, os, subprocess, sys
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
p = subprocess.Popen([HOST, "--daemon", "--page", "demos/input.html", "--app-root", "demos",
                      "--wasm", ENGINE, "--width", "420", "--height", "140", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
PASS = FAIL = 0
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode("utf-8")); p.stdin.flush()
    line = p.stdout.readline()
    return json.loads(line.decode("utf-8")) if line else None
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)
def val():
    return call({"op": "eval", "js": 'document.getElementById("q").value'}).get("value")
def key(name):
    call({"op": "event", "kind": "keydown", "key_name": name})

try:
    call({"op": "event", "kind": "click", "target": "q"})
    call({"op": "event", "kind": "text", "value": "a你🙂b"})
    check("json \\uXXXX + surrogate pair decoded and typed correctly", val() == "a你🙂b", val())
    key("left"); key("left")
    call({"op": "event", "kind": "text", "value": "中"})
    check("left x2 then insert CJK at cursor=2", val() == "a你中🙂b", val())
    key("backspace")
    check("backspace removes inserted codepoint before cursor", val() == "a你🙂b", val())
    key("left")  # cursor from 2 -> 1 (between a and 你)
    key("backspace")  # removes 'a'
    check("left then backspace removes 'a'", val() == "你🙂b", val())
    key("home"); key("delete")
    check("home then delete removes leading codepoint before cursor", val() == "🙂b", val())
    key("end"); key("backspace")
    check("end then backspace removes trailing codepoint (b), emoji intact", val() == "🙂", val())
    call({"op": "close"})
    p.wait(timeout=5)
    check("clean exit", p.returncode == 0)
finally:
    try: p.kill()
    except Exception: pass
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
