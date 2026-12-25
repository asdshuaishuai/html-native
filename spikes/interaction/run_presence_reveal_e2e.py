#!/usr/bin/env python3
"""Window presence (Dock vs ghost) and entrance reveal (fade vs none) verification.

Quantitative assertions read live NSWindow alphaValue and activation policy via host `stats` (`win_alpha` 0..100,
`dock_policy` 0=Regular Dock / 1=Accessory no-Dock). Fade durations are stretched via HN_REVEAL_MS=1800 to sample
the mid-animation alpha deterministically without flakiness.
"""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
TMP = "/tmp/hn_presence_reveal_e2e"
os.makedirs(TMP, exist_ok=True)

def page_file(name, extra_meta):
    p = os.path.join(TMP, name + ".html")
    open(p, "w", encoding="utf-8").write(
        f'<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-title" content="{name}">'
        f'<meta name="hn-window" content="360x180@900,500">{extra_meta}</head><body>ok</body></html>')
    return p

PAGES = {
    "ghost_default_popup": page_file("gp", '<meta name="hn-surface" content="popup">'),
    "explicit_ghost_win": page_file("gw", '<meta name="hn-surface" content="window"><meta name="hn-presence" content="ghost">'),
    "app_presence": page_file("ap", '<meta name="hn-presence" content="app">'),
    "window_surface": page_file("ws", '<meta name="hn-surface" content="window">'),
    "fade_default": page_file("fd", '<meta name="hn-reveal" content="fade">'),
    "reveal_none": page_file("rn", '<meta name="hn-reveal" content="none">'),
}

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def run_daemon_session(extra_env=None):
    sock = os.path.join(TMP, "s.sock")
    try: os.unlink(sock)
    except FileNotFoundError: pass
    env = dict(os.environ)
    if extra_env: env.update(extra_env)
    dp = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", TMP], env=env)
    for _ in range(60):
        if os.path.exists(sock): break
        time.sleep(0.1)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock)
    f = s.makefile("rwb", buffering=0)
    def call(o):
        f.write((json.dumps(o) + "\n").encode()); line = f.readline()
        return json.loads(line) if line else None
    return dp, call, lambda: (f.close(), s.close(), dp.terminate(), dp.wait(timeout=3))

# 1. Presence / Dock policy matrix (immediate alpha settled or reveal=none so checks are clean)
dp, call, close_all = run_daemon_session({"HN_REVEAL": "none"})
try:
    for key, expected_pol in [
        ("ghost_default_popup", 1), ("explicit_ghost_win", 1),
        ("app_presence", 0), ("window_surface", 0),
    ]:
        r = call({"op": "open", "id": key, "path": PAGES[key], "w": 360, "h": 180, "window": 1})
        time.sleep(0.35)
        st = call({"op": "stats", "id": key})
        check(f"presence {key}: dock_policy=={expected_pol}", r and r.get("ok") and st.get("dock_policy") == expected_pol, st)
        call({"op": "close", "id": key})
        time.sleep(0.15)
finally:
    close_all()

# 2. Reveal fade mid-alpha vs settled alpha (HN_REVEAL_MS=1800)
dp, call, close_all = run_daemon_session({"HN_REVEAL_MS": "1800"})
try:
    r = call({"op": "open", "id": "fade", "path": PAGES["fade_default"], "w": 360, "h": 180, "window": 1})
    t_open = time.time()
    st_early = call({"op": "stats", "id": "fade"})
    dt_early = (time.time() - t_open)
    time.sleep(2.0)
    st_late = call({"op": "stats", "id": "fade"})
    print(f"  fade early alpha={st_early.get('win_alpha')} late alpha={st_late.get('win_alpha')} (early stats dt={dt_early*1000:.0f}ms)")
    check("fade window early alpha not yet opaque (<100, distinguishes fade-in from instant show)", 0 <= st_early.get("win_alpha", -1) < 100, st_early)
    check("fade window settles to alpha=100 after HN_REVEAL_MS", st_late.get("win_alpha") == 100, st_late)
    call({"op": "close", "id": "fade"})

    call({"op": "open", "id": "none", "path": PAGES["reveal_none"], "w": 360, "h": 180, "window": 1})
    st_none = call({"op": "stats", "id": "none"})
    check("hn-reveal=none shows at full alpha immediately", st_none.get("win_alpha") == 100, st_none)
    call({"op": "close", "id": "none"})
finally:
    close_all()

# 3. HN_REVEAL=none env override beats page fade
dp, call, close_all = run_daemon_session({"HN_REVEAL": "none", "HN_REVEAL_MS": "1800"})
try:
    call({"op": "open", "id": "ovr", "path": PAGES["fade_default"], "w": 360, "h": 180, "window": 1})
    st_ovr = call({"op": "stats", "id": "ovr"})
    check("HN_REVEAL=none env overrides page fade to full alpha immediately", st_ovr.get("win_alpha") == 100, st_ovr)
    call({"op": "close", "id": "ovr"})
finally:
    close_all()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
