#!/usr/bin/env python3
"""End-to-end acceptance for the M1 host side (run via run_e2e.sh).

Covers:
  - cocoa_probe (macOS): deterministic in-process checks of host/hn_window_macos.c
    (window flags, RGBA->premultiplied CGImage orientation/alpha, mouse/key/
    scroll/close input through NSApp pump).
  - headless event_guest: old one-shot mode (interactive=0) + `--events` scripts
    (move/down/up/scroll/key/wait/close), event packet fields, relative wait
    timing, script exhaustion, `--frames N` limit, last-frame `--out` pixels.
  - CLI errors for bad --events scripts.
  - `--window --events` (titled + transparent/frameless + timeout exit) when a
    GUI session (Aqua + WindowServer) is available; SKIP otherwise.
  - old spikes/phase0 e2e is run by run_e2e.sh (not here).

Expected PNG pixels are computed from cmd/event_guest's deterministic frame:
  background = (16,24,40,255) (or alpha 0 when alpha=1)
  counter    = 40x40 at (8,8): (40+37*ev, 80+17*ev, 160+7*ev) mod 256, alpha 255
  marker     = 24x24 around last pointer event: move (255,220,64),
               down (255,64,64), up (64,255,64), scroll (64,220,255)
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SPIKE = Path(__file__).resolve().parent
OUT = SPIKE / "out"
PAGES = SPIKE / "pages"
SCRIPTS = SPIKE / "scripts"
WASM = SPIKE / "_build/wasm/release/build/cmd/event_guest/event_guest.wasm"
# HN_HOST lets the e2e run against an alternate host binary (e.g. a scratch
# build); default is the normal host/build/hn-host built by host/build.sh.
HOST = Path(os.environ.get("HN_HOST", str(ROOT / "host/build/hn-host")))
PROBE = SPIKE / "_build/cocoa_probe"
PAGE = PAGES / "event_guest.txt"
PAGE_TRANSPARENT = PAGES / "event_guest_transparent.txt"

BG = (16, 24, 40, 255)
MARKER = {
    1: (255, 220, 64, 255),
    2: (255, 64, 64, 255),
    3: (64, 255, 64, 255),
    4: (64, 220, 255, 255),
}
EV = {1: "move", 2: "down", 3: "up", 4: "scroll", 5: "key-down", 6: "key-up",
      7: "text", 8: "focus-in", 9: "focus-out"}

passed = 0
failed = 0
skipped = 0


def section(title: str) -> None:
    print(f"\n== {title}")


def check(cond: bool, desc: str, detail: str = "") -> bool:
    global passed, failed
    if cond:
        passed += 1
        print(f"  ok   {desc}")
    else:
        failed += 1
        print(f"  FAIL {desc}")
        if detail:
            for line in detail.rstrip().splitlines()[:14]:
                print(f"       {line}")
    return bool(cond)


def skip(desc: str) -> None:
    global skipped
    skipped += 1
    print(f"  skip {desc}")


def run(cmd: list, timeout: float = 30.0) -> tuple[int, str, str, float]:
    t0 = time.monotonic()
    try:
        p = subprocess.run([str(c) for c in cmd], cwd=str(ROOT), capture_output=True,
                           text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr, (time.monotonic() - t0) * 1000.0
    except subprocess.TimeoutExpired as e:
        return 124, (e.stdout or ""), (e.stderr or "") + "\n[verify] TIMEOUT", (time.monotonic() - t0) * 1000.0


def block_color(ev_count: int) -> tuple[int, int, int, int]:
    return ((40 + ev_count * 37) % 256, (80 + ev_count * 17) % 256,
            (160 + ev_count * 7) % 256, 255)


EV_RE = re.compile(
    r"guest: event #(\d+) kind=(-?\d+) x=([-\d.eE+]+) y=([-\d.eE+]+) "
    r"dx=([-\d.eE+]+) dy=([-\d.eE+]+) key=(-?\d+) mods=(-?\d+) "
    r"text_len=(-?\d+)(?: text=\"([^\"]*)\")? at_ms=(-?\d+)"
)
SUM_RE = re.compile(
    r"guest: summary interactive=(\d+) open_rc=(-?\d+) frames=(\d+) events=(\d+) "
    r"next_rc=(-?\d+) width=(\d+) height=(\d+) elapsed_ms=(\d+)"
)


def parse_events(log: str) -> list[dict]:
    out = []
    for m in EV_RE.finditer(log):
        out.append({
            "n": int(m.group(1)),
            "kind": int(m.group(2)),
            "x": float(m.group(3)),
            "y": float(m.group(4)),
            "dx": float(m.group(5)),
            "dy": float(m.group(6)),
            "key": int(m.group(7)),
            "mods": int(m.group(8)),
            "text_len": int(m.group(9)),
            "text": m.group(10) if m.group(10) is not None else "",
            "at_ms": int(m.group(11)),
        })
    return out


def parse_summary(log: str) -> dict | None:
    m = SUM_RE.search(log)
    if not m:
        return None
    return {
        "interactive": int(m.group(1)),
        "open_rc": int(m.group(2)),
        "frames": int(m.group(3)),
        "events": int(m.group(4)),
        "next_rc": int(m.group(5)),
        "width": int(m.group(6)),
        "height": int(m.group(7)),
        "elapsed_ms": int(m.group(8)),
    }


def kinds(events: list[dict]) -> list[int]:
    return [e["kind"] for e in events]


def is_subsequence(needle: list[int], hay: list[int]) -> bool:
    it = iter(hay)
    return all(any(x == y for y in it) for x in needle)


def open_png(path: Path, w: int, h: int, label: str):
    check(path.exists(), f"{label}: PNG exists")
    if not path.exists():
        return None
    check(path.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n", f"{label}: PNG signature")
    img = Image.open(path)
    img.load()
    img = img.convert("RGBA")
    check(img.size == (w, h), f"{label}: PNG size {w}x{h} (got {img.size[0]}x{img.size[1]})")
    return img


def px(img, x: int, y: int) -> tuple:
    return img.getpixel((x, y))


# ---------------------------------------------------------------------------

def test_cocoa_probe() -> None:
    section("A. cocoa_probe: window backend in-process (macOS)")
    if sys.platform != "darwin":
        skip("cocoa_probe: not macOS")
        return
    if not PROBE.exists():
        skip(f"cocoa_probe not built at {PROBE.relative_to(ROOT)}")
        return
    rc, out, err, wall = run([PROBE, OUT], timeout=30)
    check(rc == 0, "cocoa_probe exit 0", out[-1500:] + "\n" + err[-1500:])
    m = re.search(r"PROBE RESULT: (\d+) passed, (\d+) failed", out)
    check(m is not None and m.group(2) == "0" and int(m.group(1)) >= 50,
          f"cocoa_probe all checks passed ({m.group(1) if m else '?'} passed, "
          f"{m.group(2) if m else '?'} failed)",
          out[-2500:])
    for needle in [
        "titled style = Titled|Closable|Miniaturizable, not Resizable",
        "snapshot top-left = red",
        "snapshot bottom-left = blue",
        "mouseDown at CSS (100,50) -> down button 0",
        "mouseUp at CSS (100,50) -> up button 0",
        "mouseMoved at CSS (60,40) -> move",
        "mouseDragged at CSS (70,45) -> move",
        "rightMouseDown/Up -> down/up button 2",
        "otherMouseDown/Up -> down/up button 1 [middle]",
        "wheel down -> scroll dy=+16",
        "wheel up -> scroll dy=-16",
        "keyDown 'a' -> key=PRINTABLE(26) text=\"a\" mods=0",
        "keyUp 'a' -> key=PRINTABLE(26), no text",
        "shift+'a' -> mods=1 text=\"A\"",
        "Esc keyDown -> on_close",
        "transparent bottom-right alpha=0",
        "semi-transparent center preserves alpha ~128",
        "WindowServer: titled window on screen, normal layer 0",
        "WindowServer CGWindowList: own window on screen",
        "WindowServer: floating level layer=3 for always-on-top",
        "WindowServer: frameless window bounds = 320x200 content",
        "performClose -> delegate windowShouldClose -> on_close",
        "Cmd+W -> on_close",
    ]:
        check(needle in out, f"probe: {needle}")
    # NSView snapshots saved by the probe (what Cocoa actually drew).
    snap_opaque = OUT / "cocoa-probe-opaque.png"
    snap_alpha = OUT / "cocoa-probe-alpha.png"
    check(snap_opaque.exists() and snap_alpha.exists(),
          "probe saved NSView snapshots (cocoa-probe-opaque.png / cocoa-probe-alpha.png)")
    if snap_opaque.exists():
        im = Image.open(snap_opaque).convert("RGBA")
        check(im.size == (320, 200), f"opaque snapshot 320x200 (got {im.size})")
        check(im.getpixel((10, 10)) == (255, 0, 0, 255), "opaque snapshot top-left = red")
        check(im.getpixel((10, 190)) == (0, 0, 255, 255), "opaque snapshot bottom-left = blue")
    if snap_alpha.exists():
        im = Image.open(snap_alpha).convert("RGBA")
        check(im.getpixel((310, 190))[3] == 0, "alpha snapshot transparent pixel preserved (alpha=0)")
        check(im.getpixel((160, 100))[3] in range(120, 137), "alpha snapshot center alpha ~128")
    print(f"  info cocoa_probe wall={wall:.0f} ms")


def test_oneshot() -> None:
    section("B. old headless one-shot (no --window/--events)")
    png = OUT / "oneshot.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE, "--out", png,
        "--width", "640", "--height", "400", "--bench",
    ])
    check(rc == 0, "one-shot exit 0", err[-1500:])
    s = parse_summary(err)
    check(s is not None and s["interactive"] == 0 and s["frames"] == 1
          and s["events"] == 0 and s["next_rc"] == 0 and s["open_rc"] == -1,
          f"one-shot summary: interactive=0 frames=1 events=0 open_rc=-1 (got {s})",
          err[-1500:])
    check("guest: window.open skipped" in err, "one-shot: guest did not call window.open")
    check("host=headless" in out, "bench still prints host=headless", out[-800:])
    img = open_png(png, 640, 400, "one-shot")
    if img:
        check(px(img, 20, 20) == block_color(0), f"one-shot: counter block = {block_color(0)} (got {px(img,20,20)})")
        check(px(img, 300, 300) == BG, f"one-shot: background = {BG} (got {px(img,300,300)})")
        check(px(img, 100, 80) == BG, "one-shot: no marker before any event")
    print(f"  info one-shot wall={wall:.0f} ms")


def test_headless_events() -> None:
    section("C. headless --events: move/down/up/scroll/keys/close + last frame")
    png = OUT / "headless-events.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE, "--events", SCRIPTS / "headless.txt",
        "--width", "640", "--height", "400", "--out", png, "--bench", "--verbose",
        "--timeout-ms", "8000",
    ])
    check(rc == 0, "headless --events exit 0", err[-2000:])
    check("guest: interactive=1" in err, "app.interactive() == 1 under --events")
    check("guest: window.open rc=-1" in err,
          "--events headless: window.open -> -1 (no window capability)")
    events = parse_events(err)
    check(kinds(events) == [1, 2, 3, 4, 5, 6, 5],
          f"event kinds = move,down,up,scroll,key-down,key-up,key-down (got {kinds(events)})",
          err[-2500:])
    if len(events) == 7:
        e = events
        check(e[0]["x"] == 100 and e[0]["y"] == 80, "move: x=100 y=80")
        check(e[1]["kind"] == 2 and e[1]["key"] == 0 and e[1]["x"] == 100 and e[1]["y"] == 80,
              "down: button 0 at (100,80)")
        check(e[2]["kind"] == 3 and e[2]["key"] == 0 and e[2]["x"] == 100 and e[2]["y"] == 80,
              "up: button 0 at (100,80)")
        check(e[3]["dx"] == 12 and e[3]["dy"] == 34 and e[3]["x"] == 120 and e[3]["y"] == 90,
              "scroll: dx=12 dy=34 x=120 y=90")
        check(e[4]["key"] == 26 and e[4]["mods"] == 0 and e[4]["text_len"] == 1
              and e[4]["text"] == "a", f"key down a: key=26 text='a' (got {e[4]})")
        check(e[5]["key"] == 26 and e[5]["text_len"] == 0,
              f"key up a: key=26 no text (got {e[5]})")
        check(e[6]["key"] == 1 and e[6]["text_len"] == 0,
              f"key down escape: key=1 (got {e[6]})")
    check("guest: event.next -> -1" in err, "script close -> event.next -1")
    s = parse_summary(err)
    check(s is not None and s["interactive"] == 1 and s["open_rc"] == -1
          and s["frames"] == 8 and s["events"] == 7 and s["next_rc"] == -1
          and s["width"] == 640 and s["height"] == 400,
          f"summary: frames=8 events=7 next_rc=-1 640x400 (got {s})", err[-1500:])
    check("event.next -> kind=1" in err and "event.next -> kind=4" in err,
          "--verbose traces event.next packets")
    check(wall >= 35, f"wait 40 / close honors relative timing (wall {wall:.0f} ms)")
    img = open_png(png, 640, 400, "headless-events")
    if img:
        check(px(img, 20, 20) == block_color(7), f"final frame counter block = {block_color(7)} (got {px(img,20,20)})")
        check(px(img, 120, 90) == MARKER[4], f"final frame marker = scroll color at (120,90) (got {px(img,120,90)})")
        check(px(img, 110, 80) == MARKER[4], "marker covers 24x24 around last pointer event")
        check(px(img, 100, 50) == BG, "background outside marker/block unchanged")
    print(f"  info headless --events wall={wall:.0f} ms")


def test_frames_limit() -> None:
    section("D. --frames 3 in interactive mode: next returns -1 after 3 presents")
    png = OUT / "frames-limit.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE, "--events", SCRIPTS / "headless.txt",
        "--frames", "3", "--width", "640", "--height", "400", "--out", png,
        "--bench", "--timeout-ms", "8000",
    ])
    check(rc == 0, "--frames 3 exit 0", err[-1500:])
    events = parse_events(err)
    check(kinds(events) == [1, 2],
          f"only first 2 events delivered before frames limit (got {kinds(events)})",
          err[-2000:])
    check("guest: event.next -> -1" in err, "frames limit -> event.next -1")
    s = parse_summary(err)
    check(s is not None and s["frames"] == 3 and s["events"] == 2 and s["next_rc"] == -1,
          f"summary: frames=3 events=2 next_rc=-1 (got {s})", err[-1500:])
    img = open_png(png, 640, 400, "frames-limit")
    if img:
        check(px(img, 20, 20) == block_color(2), f"final frame counter block = {block_color(2)} (got {px(img,20,20)})")
        check(px(img, 100, 80) == MARKER[2], f"final marker = down color at (100,80) (got {px(img,100,80)})")


def test_timing() -> None:
    section("E. relative wait timing (150 ms / 100 ms)")
    png = OUT / "timing.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE, "--events", SCRIPTS / "timing.txt",
        "--width", "320", "--height", "200", "--out", png, "--timeout-ms", "8000",
    ])
    check(rc == 0, "timing script exit 0", err[-1500:])
    events = parse_events(err)
    check(kinds(events) == [1, 2, 4], f"timing event kinds = move,down,scroll (got {kinds(events)})")
    if len(events) == 3:
        # Script waits are relative to the first event.next call: move@0, down@150, scroll@250.
        # A slow frame on CI can make the guest ask for the next event late; the host then
        # legitimately delivers several already-due events back-to-back (delta 0). Assert the
        # absolute due-time lower bounds instead of inter-event deltas.
        check(events[1]["at_ms"] >= 140, f"down delivered after >= 150 ms wait (at {events[1]['at_ms']} ms)")
        check(events[2]["at_ms"] >= 240, f"scroll delivered after >= 250 ms cumulative wait (at {events[2]['at_ms']} ms)")
        check(events[0]["at_ms"] < 120, f"first event delivered promptly (at {events[0]['at_ms']} ms)")
    s = parse_summary(err)
    check(s is not None and s["frames"] == 4 and s["events"] == 3 and s["next_rc"] == -1,
          f"summary: frames=4 events=3 (got {s})")
    check(wall >= 230, f"close after waits -> wall >= 230 ms (wall {wall:.0f} ms)")
    img = open_png(png, 320, 200, "timing")
    if img:
        check(px(img, 20, 20) == block_color(3), f"counter block = {block_color(3)} (got {px(img,20,20)})")
        check(px(img, 30, 40) == MARKER[4], f"marker = scroll color at (30,40) (got {px(img,30,40)})")


def test_trailing_wait_and_empty() -> None:
    section("F. script exhaustion / trailing wait / empty script")
    png = OUT / "trailing-wait.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE, "--events", SCRIPTS / "trailing_wait.txt",
        "--width", "200", "--height", "120", "--out", png, "--timeout-ms", "8000",
    ])
    check(rc == 0, "trailing-wait exit 0", err[-1500:])
    events = parse_events(err)
    check(kinds(events) == [1], f"trailing-wait: one move event (got {kinds(events)})")
    s = parse_summary(err)
    check(s is not None and s["frames"] == 2 and s["events"] == 1 and s["next_rc"] == -1,
          f"trailing-wait: frames=2 events=1 next_rc=-1 (got {s})")
    check(wall >= 100, f"trailing wait 120 ms honored before implicit exit (wall {wall:.0f} ms)")
    img = open_png(png, 200, 120, "trailing-wait")
    if img:
        check(px(img, 20, 20) == block_color(1), f"counter block = {block_color(1)} (got {px(img,20,20)})")
        check(px(img, 5, 6) == MARKER[1], f"marker = move color at (5,6) (got {px(img,5,6)})")

    png = OUT / "empty.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE, "--events", SCRIPTS / "empty.txt",
        "--width", "200", "--height", "120", "--out", png, "--timeout-ms", "8000",
    ])
    check(rc == 0, "empty script exit 0", err[-1500:])
    events = parse_events(err)
    check(len(events) == 0, f"empty script: no events (got {kinds(events)})")
    s = parse_summary(err)
    check(s is not None and s["frames"] == 1 and s["events"] == 0 and s["next_rc"] == -1,
          f"empty script: exhaustion -> first event.next -1 (got {s})")
    check(wall < 3000, f"empty script exits promptly (wall {wall:.0f} ms)")
    img = open_png(png, 200, 120, "empty")
    if img:
        check(px(img, 20, 20) == block_color(0), "empty script: initial frame written")


def test_cli_errors() -> None:
    section("G. --events script errors (exit 2)")
    rc, out, err, _ = run([
        HOST, "--wasm", WASM, "--page", PAGE,
        "--events", SCRIPTS / "bad_unknown.txt",
    ])
    check(rc == 2, f"unknown script command -> exit 2 (got {rc})", err[-800:])
    check("bad_unknown.txt:3" in err and "bogus" in err,
          "error names file:line and the bad command", err[-800:])
    rc, out, err, _ = run([
        HOST, "--wasm", WASM, "--page", PAGE,
        "--events", SCRIPTS / "bad_key.txt",
    ])
    check(rc == 2, f"unknown key name -> exit 2 (got {rc})", err[-800:])
    check("bad_key.txt:2" in err and "nosuchkey" in err,
          "error names file:line and the bad key", err[-800:])
    rc, out, err, _ = run([
        HOST, "--wasm", WASM, "--page", PAGE,
        "--events", "/nonexistent/nope.txt",
    ])
    check(rc == 2, f"missing --events file -> exit 2 (got {rc})", err[-800:])
    rc, out, err, _ = run([
        HOST, "--wasm", WASM, "--page", PAGE,
        "--events", SCRIPTS / "headless.txt", "--frames", "0",
    ])
    check(rc == 2, f"--frames 0 -> exit 2 (got {rc})", err[-800:])


def gui_available() -> bool:
    if sys.platform != "darwin":
        return False
    try:
        mgr = subprocess.run(["launchctl", "managername"], capture_output=True,
                             text=True, timeout=5).stdout.strip()
        ws = subprocess.run(["pgrep", "-x", "WindowServer"], capture_output=True,
                            timeout=5).returncode == 0
        return mgr == "Aqua" and ws
    except Exception:
        return False


def test_window() -> None:
    section("H. --window --events real-window scripted smoke")
    if not gui_available():
        skip("no GUI session (Aqua + WindowServer required) — window smoke skipped")
        return
    if not HOST.exists():
        skip("host binary missing")
        return

    # H1: titled window, scripted events merged with real ones.
    png = OUT / "window-events.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE,
        "--window", "--events", SCRIPTS / "window_smoke.txt",
        "--width", "480", "--height", "320", "--out", png,
        "--bench", "--verbose", "--timeout-ms", "8000",
    ])
    check(rc == 0, "titled window smoke exit 0", err[-2500:])
    check('[hn_window] open title="hn event guest" content=480x320 flags=0x00 style=7' in err,
          "backend opened titled NSWindow 480x320 (style=7)",
          "\n".join(l for l in err.splitlines() if "hn_window" in l))
    check("visible=1" in err and "hn_window" in err, "window is visible=1")
    check("[hn_window] closed" in err, "window closed on exit (no leftover window)")
    check("guest: window.open rc=0 viewport=480x320" in err,
          "guest window.open -> 0; app.width/height follow actual content size")
    events = parse_events(err)
    script_kinds = [1, 2, 3, 4, 5, 6, 5]
    check(is_subsequence(script_kinds, kinds(events)),
          f"scripted event kinds delivered in order (got {kinds(events)})", err[-2500:])
    check("guest: event.next -> -1" in err, "script close -> event.next -1")
    s = parse_summary(err)
    check(s is not None and s["interactive"] == 1 and s["open_rc"] == 0
          and s["next_rc"] == -1 and s["events"] >= 7 and s["frames"] >= 8,
          f"summary: interactive=1 open_rc=0 frames>=8 events>=7 (got {s})", err[-1500:])
    check(wall >= 180, f"wait 250 before close honored (wall {wall:.0f} ms)")
    check("host=window" in out, "bench identifies window mode (host=window)", out[-600:])
    img = open_png(png, 480, 320, "window-events")
    if img:
        # Real focus/OS events may add pixels; deterministic checks only for the
        # pure-script case (events == 7).
        if s is not None and s["events"] == 7:
            check(px(img, 220, 140) == MARKER[4], "window final frame marker at last pointer (220,140)")
            check(px(img, 20, 20) == block_color(7), "window final frame counter block")
        else:
            print(f"  info extra real events present (events={s['events'] if s else '?'}); skipping exact pixels")
    print(f"  info titled window smoke wall={wall:.0f} ms")

    # H2: frameless + transparent window, alpha preserved in --out.
    png = OUT / "window-transparent.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE_TRANSPARENT,
        "--window", "--events", SCRIPTS / "window_transparent.txt",
        "--width", "320", "--height", "200", "--out", png,
        "--timeout-ms", "8000",
    ])
    check(rc == 0, "transparent window smoke exit 0", err[-2500:])
    check('[hn_window] open title="hn event guest (transparent)" content=320x200 flags=0x03 style=0' in err,
          "backend opened frameless+transparent NSWindow (flags=0x03 style=0)",
          "\n".join(l for l in err.splitlines() if "hn_window" in l))
    check("[hn_window] closed" in err, "transparent window closed on exit")
    check("guest: window.open rc=0 viewport=320x200" in err, "transparent window.open -> 0")
    events = parse_events(err)
    check(is_subsequence([1, 2, 3], kinds(events)),
          f"transparent script events delivered (got {kinds(events)})")
    s = parse_summary(err)
    img = open_png(png, 320, 200, "window-transparent")
    if img:
        alphas = [img.getpixel((x, y))[3] for x in range(0, 320, 4) for y in range(0, 200, 4)]
        check(any(a == 0 for a in alphas), "transparent frame: alpha=0 background pixels in --out PNG")
        check(any(a == 255 for a in alphas), "transparent frame: opaque marker/counter pixels in --out PNG")
        check(px(img, 0, 0)[3] == 0, "transparent frame: top-left pixel alpha=0")
        if s is not None and s["events"] == 3:
            check(px(img, 20, 20) == block_color(3), f"transparent counter block = {block_color(3)} (got {px(img,20,20)})")
            check(px(img, 100, 100) == MARKER[3], f"transparent marker = up color at (100,100) (got {px(img,100,100)})")
    print(f"  info transparent window smoke wall={wall:.0f} ms")

    # H3: --window without --events: keeps running until --timeout-ms budget,
    # then event.next -> -1, last frame saved, window closed.
    png = OUT / "window-timeout.png"
    rc, out, err, wall = run([
        HOST, "--wasm", WASM, "--page", PAGE,
        "--window", "--width", "320", "--height", "200", "--out", png,
        "--timeout-ms", "400",
    ])
    check(rc == 0, "window timeout run exit 0 (valid frame)", err[-2000:])
    check("wall-clock budget 400 ms exceeded" in err, "hard --timeout-ms budget enforced in window mode", err[-1500:])
    check("[hn_window] open" in err and "[hn_window] closed" in err,
          "window opened and closed on timeout exit")
    s = parse_summary(err)
    # A stray mouseMoved can be delivered if the new window appears under the pointer, so
    # events may be > 0 (each event repaints once). Essential invariants: opened, ran until
    # the timeout budget, closed with next_rc=-1, and saved the last frame's counters.
    check(s is not None and s["open_rc"] == 0 and s["frames"] >= 1
          and s["frames"] == s["events"] + 1 and s["next_rc"] == -1,
          f"window timeout summary: open_rc=0 frames=events+1 next_rc=-1 (got {s})", err[-1500:])
    check(350 <= wall <= 6000, f"window run bounded by timeout (wall {wall:.0f} ms)")
    img = open_png(png, 320, 200, "window-timeout")
    if img and s is not None:
        want_px = block_color(s["events"])
        check(px(img, 20, 20) == want_px,
              f"window timeout: last frame saved to --out (ev_count={s['events']}) (got {px(img,20,20)} want {want_px})")
    print(f"  info window timeout wall={wall:.0f} ms")


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    for p in OUT.glob("*"):
        if p.is_file():
            p.unlink()

    section("0. prerequisites")
    def _show(p: Path) -> str:
        try:
            return str(p.relative_to(ROOT))
        except ValueError:
            return str(p)

    check(WASM.exists(), f"event_guest.wasm built at {_show(WASM)}")
    check(HOST.exists(), f"host built at {_show(HOST)}")
    if not WASM.exists() or not HOST.exists():
        print("\nRESULT: prerequisites missing — build first (run_e2e.sh)")
        return 1

    test_cocoa_probe()
    test_oneshot()
    test_headless_events()
    test_frames_limit()
    test_timing()
    test_trailing_wait_and_empty()
    test_cli_errors()
    test_window()

    print(f"\n== RESULT: {passed} passed, {failed} failed, {skipped} skipped")
    if failed:
        print("FAILED")
        return 1
    print("PASS: M1 window/event e2e checks")
    return 0


if __name__ == "__main__":
    sys.exit(main())
