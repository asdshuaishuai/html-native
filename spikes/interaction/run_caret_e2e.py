#!/usr/bin/env python3
"""IME caret screen-anchor projection e2e: 2D flow, HTML-in-Canvas scaled placement, 3D rotated plane."""
import json, os, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def probe_caret(page, w, h, target_id, chars):
    p = subprocess.Popen([HOST, "--daemon", "--page", page, "--app-root", ".",
                          "--wasm", ENGINE, "--width", str(w), "--height", str(h), "--timeout-ms", "0"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    def call(o):
        p.stdin.write((json.dumps(o) + "\n").encode("utf-8")); p.stdin.flush()
        return json.loads(p.stdout.readline().decode("utf-8"))
    call({"op": "event", "kind": "click", "target": target_id})
    time.sleep(0.12)
    call({"op": "event", "kind": "text", "value": chars})
    time.sleep(0.15)
    last_pts = [int(l.split("caret: ")[-1].strip().split(",")[0]) for l in []]
    rstats = call({"op": "stats"})
    call({"op": "close"})
    p.wait(timeout=5)
    err = p.stderr.read().decode("utf-8")
    pts = []
    for line in err.splitlines():
        if "caret: " in line:
            parts = line.split("caret: ")[-1].strip().split(",")
            pts.append((int(parts[0]), int(parts[1]), int(parts[2]), int(parts[3])))
    return pts, rstats

# 1. Normal 2D flow
p2d, s2d = probe_caret("demos/input.html", 420, 140, "q", "abcd")
check("2D flow caret reported after focus & typing", len(p2d) >= 2, p2d)
check("2D flow caret moves right as text grows", p2d[-1][0] > p2d[0][0] + 10, p2d)

# 2. HTML-in-Canvas placed card input
pcv, scv = probe_caret("demos/html-in-canvas/demo.html", 720, 520, "inputA", "abcd")
check("canvas drawable input caret reported", len(pcv) >= 2, pcv)
check("canvas drawable caret inside placed card region (x>30, x<300)", 30 < pcv[-1][0] < 300, pcv)

# 3. 3D rotated HTML plane input
p3d, s3d = probe_caret("demos/html3d-tex.html", 860, 560, "q3d", "abcd")
check("3D plane input caret reported via 3D forward projection", len(p3d) >= 2, p3d)
check("3D plane caret lies on the rendered 3D input surface (x in 230..480, y in 200..310)", 230 < p3d[-1][0] < 480 and 200 < p3d[-1][1] < 310, p3d)
check("3D plane caret advances right with typing", p3d[-1][0] > p3d[0][0] + 10, p3d)

check("host stats receives 2D caret_x", s2d.get("caret_x", -1) == p2d[-1][0], s2d)
check("host stats receives canvas drawable caret_x", scv.get("caret_x", -1) == pcv[-1][0], scv)
check("host stats receives 3D projected caret_x", s3d.get("caret_x", -1) == p3d[-1][0], s3d)

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
