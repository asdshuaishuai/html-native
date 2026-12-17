#!/usr/bin/env python3
"""End-to-end acceptance for the Phase 0 host spike (run via run_e2e.sh).

Covers:
  - MoonBit wasm guest -> C host -> PNG: page/asset/log/now_ms/width/height/
    event.poll/frame.present call chain, byte-exact fnv checks, full-pixel PNG
    verification (verify_png.py), grow-retry buffer contract.
  - asset traversal / absolute path / symlink-escape denial, missing asset.
  - MoonBit native host (host/build/hn-host-mb): same PNG byte-for-byte.
  - --html inline page, --frames N, --width/--height, PPM output, timeout.
  - WASI stdout (println -> fd_write), trap reporting + exit codes, frame
    validation error codes, usage errors.
  - engine placeholder (engine/_build/wasm/release/build/cmd/engine/engine.wasm)
    with page + asset loading if present.
"""

from __future__ import annotations

import subprocess
import sys
import time
from pathlib import Path

from PIL import Image

from verify_png import expected_guest_frame, verify_guest, verify_structure

ROOT = Path(__file__).resolve().parents[2]
SPIKE = Path(__file__).resolve().parent
OUT = SPIKE / "out"
APP = SPIKE / "app"
PAGE = APP / "page.html"
WASM_DIR = SPIKE / "_build/wasm/release/build/cmd"
GUEST = WASM_DIR / "guest/guest.wasm"
BAD_FRAME = WASM_DIR / "bad_frame/bad_frame.wasm"
TRAP = WASM_DIR / "trap/trap.wasm"
WASI_PROBE = WASM_DIR / "wasi_probe/wasi_probe.wasm"
HOST_C = ROOT / "host/build/hn-host"
HOST_MB = ROOT / "host/build/hn-host-mb"
ENGINE = ROOT / "engine/_build/wasm/release/build/cmd/engine/engine.wasm"
ENGINE_PAGE = ROOT / "demos/pseudo3d/showcase.html"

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
            for line in detail.rstrip().splitlines()[:12]:
                print(f"       {line}")
    return bool(cond)


def skip(desc: str) -> None:
    global skipped
    skipped += 1
    print(f"  skip {desc}")


def run(cmd: list, cwd: Path | None = None) -> tuple[int, str, str]:
    p = subprocess.run(
        [str(c) for c in cmd],
        cwd=str(cwd or ROOT),
        capture_output=True,
        text=True,
    )
    return p.returncode, p.stdout, p.stderr


def fnv1a64(data: bytes) -> int:
    h = 14695981039346656037
    for b in data:
        h ^= b
        h = (h * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h


_expected_cache: dict[tuple[int, int], bytes] = {}


def expected_frame(w: int, h: int) -> bytes:
    if (w, h) not in _expected_cache:
        _expected_cache[(w, h)] = expected_guest_frame(w, h)
    return _expected_cache[(w, h)]


def check_guest_png(path: Path, w: int, h: int, label: str) -> None:
    check(path.exists(), f"{label}: PNG exists")
    if not path.exists():
        return
    with Image.open(path) as img:
        img.load()
        errs = verify_guest(img, w, h)
    check(not errs, f"{label}: PNG {w}x{h} all pixels match guest formula", "; ".join(errs))
    check(path.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n", f"{label}: PNG signature")


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    # Keep bench outputs; only clear the e2e scenario artifacts.
    for p in OUT.glob("*"):
        if p.is_file() and not p.name.startswith("bench"):
            p.unlink()

    for label, path in [
        ("C host", HOST_C),
        ("MoonBit native host", HOST_MB),
        ("guest.wasm", GUEST),
        ("bad_frame.wasm", BAD_FRAME),
        ("trap.wasm", TRAP),
        ("wasi_probe.wasm", WASI_PROBE),
    ]:
        check(path.exists(), f"prerequisite: {label} built ({path.relative_to(ROOT)})")
    if failed:
        return 1

    page_bytes = PAGE.read_bytes()
    page_fnv = fnv1a64(page_bytes)
    hello = (APP / "hello.txt").read_bytes()
    nested = (APP / "sub/nested.txt").read_bytes()
    frame960 = expected_frame(960, 600)
    frame960_fnv = fnv1a64(frame960)
    frame320 = expected_frame(320, 200)
    frame320_fnv = fnv1a64(frame320)

    # ------------------------------------------------------------------ A
    section("A. MoonBit wasm guest -> C host -> PNG (960x600, verbose)")
    symlink = APP / "evil-link.txt"
    if symlink.is_symlink() or symlink.exists():
        symlink.unlink()
    symlink.symlink_to("/etc/passwd")
    png_c = OUT / "phase0-c.png"
    try:
        rc, bench, log = run(
            [HOST_C, "--wasm", GUEST, "--page", PAGE, "--out", png_c,
             "--bench", "--verbose"]
        )
    finally:
        if symlink.is_symlink():
            symlink.unlink()
    check(rc == 0, "exit code 0", log[-2000:])
    check(f"page={PAGE} ({len(page_bytes)} bytes, fnv=0x{page_fnv:016x})" in log,
          "host served page bytes + fnv to guest (host page log)")
    check(f"guest: page bytes={len(page_bytes)} fnv1a64={page_fnv}" in log,
          "guest read page via hn:os/app.page; fnv matches host page")
    check(f"guest: app.page probe cap=16 rc={len(page_bytes)}" in log,
          "app.page grow-retry: small probe returns full length")
    check(f"cap=16) -> len={len(page_bytes)} (copied 16)" in log,
          "app.page grow-retry: host copied only 16 bytes on probe")
    check(f"guest: asset hello.txt bytes={len(hello)} fnv1a64={fnv1a64(hello)}" in log,
          "guest read asset hello.txt via hn:os/app.asset; fnv matches file")
    check(f"guest: asset sub/nested.txt bytes={len(nested)} fnv1a64={fnv1a64(nested)}" in log,
          "guest read nested asset sub/nested.txt; fnv matches file")
    check('app.asset("hello.txt") -> ' in log and "app.asset(\"hello.txt\") -> " in log,
          "host verbose trace of asset resolution")
    for name, want in [
        ("../page.html", -2),
        ("/etc/passwd", -2),
        ("sub/../hello.txt", -2),
        ("missing.txt", -1),
        ("evil-link.txt", -2),
    ]:
        check(f"guest: asset {name} rc={want}" in log,
              f"asset({name!r}) -> {want} ({'denied' if want == -2 else 'not found'})")
    check("app.asset(\"../page.html\") -> denied (-2)" in log,
          "host log: '..' traversal denied")
    check("app.asset(\"evil-link.txt\") -> denied (-2)" in log,
          "host log: symlink escape denied")
    check(f"[hn:os] frame.present #1: 960x600 rgba=2304000 bytes fnv=0x{frame960_fnv:016x} -> accepted" in log,
          "host accepted frame; fnv matches expected RGBA bytes")
    check(f"guest: presented frame=0 bytes=2304000 fnv1a64={frame960_fnv}" in log,
          "guest frame fnv == host frame fnv == expected frame bytes")
    check("guest: event.poll -> 1" in log, "host event.poll returned quit (1) after 1 frame")
    check("guest: exit frames=1" in log, "guest exited event loop cleanly")
    check("present_bytes=2304000" in bench and "present_errors=0" in bench,
          "bench: present_bytes=2304000, 0 errors")
    check("present_calls=1" in bench, "bench: present_calls=1")
    check("page=2 " in bench or "page=2 asset=" in bench or "page=2\n" in bench,
          "bench: guest made 2 app.page calls (probe + retry)", bench)
    check("asset=9 " in bench or "asset=9\n" in bench,
          "bench: guest made 9 app.asset calls (2x2 reads + 5 probes)", bench)
    check("width=1 height=1" in bench, "bench: guest queried viewport width/height")
    check("poll=1" in bench, "bench: event.poll called once")
    m_elapsed = log.rfind("guest: exit frames=1 elapsed_ms=")
    check(m_elapsed >= 0, "guest elapsed_ms reported")
    check_guest_png(png_c, 960, 600, "C host guest")
    png_c_bytes = png_c.read_bytes() if png_c.exists() else b""

    # after symlink removal: same probe must be -1 (not found)
    rc2, _, log2 = run([HOST_C, "--wasm", GUEST, "--page", PAGE,
                        "--out", OUT / "phase0-c-after.png"])
    check(rc2 == 0 and "guest: asset evil-link.txt rc=-1" in log2,
          "symlink removed -> asset(evil-link.txt) rc=-1")

    # ------------------------------------------------------------------ B
    section("B. MoonBit native host (main.mbt -> C shim -> Wasmtime) parity")
    png_mb = OUT / "phase0-mb.png"
    rc, bench_mb, log_mb = run(
        [HOST_MB, "--wasm", GUEST, "--page", PAGE, "--out", png_mb, "--bench"]
    )
    check(rc == 0, "MoonBit native host exit code 0", log_mb[-2000:])
    check(f"guest: presented frame=0 bytes=2304000 fnv1a64={frame960_fnv}" in log_mb,
          "MoonBit host: guest frame fnv matches expected")
    check(f"frame_fnv=0x{frame960_fnv:016x}" in bench_mb,
          "MoonBit host: bench frame fnv matches expected")
    check("host_bytes=" in bench_mb and "host=headless" in bench_mb,
          "MoonBit host: bench reports host_bytes")
    if png_c_bytes and png_mb.exists():
        check(png_mb.read_bytes() == png_c_bytes,
              "MoonBit native host PNG is byte-identical to C host PNG")
    else:
        check(False, "MoonBit native host PNG produced")
    check_guest_png(png_mb, 960, 600, "MoonBit host guest")

    # MoonBit host: --help and usage error exit codes propagate via @env.exit
    rc, out, _ = run([HOST_MB, "--help"])
    check(rc == 0 and "usage:" in out, "MoonBit host --help -> exit 0, usage on stdout")
    rc, out, err = run([HOST_MB, "--wasm", GUEST])
    check(rc == 2 and "exactly one of --page or --html" in err,
          "MoonBit host usage error -> exit 2")

    # ------------------------------------------------------------------ C
    section("C. --html inline page + --app-root")
    html = "<h1>inline html page</h1>"
    png_html = OUT / "phase0-html.png"
    rc, _, log = run(
        [HOST_C, "--wasm", GUEST, "--html", html, "--app-root", APP,
         "--out", png_html]
    )
    check(rc == 0, "--html run exit 0", log[-1000:])
    hb = html.encode()
    check(f"guest: page bytes={len(hb)} fnv1a64={fnv1a64(hb)}" in log,
          "--html: guest received exact inline page bytes")
    check(f"page=<--html> ({len(hb)} bytes, fnv=0x{fnv1a64(hb):016x})" in log,
          "--html: host page log matches")
    check_guest_png(png_html, 960, 600, "--html")

    # ------------------------------------------------------------------ D
    section("D. --frames 5 (multi-frame present + poll loop)")
    png5 = OUT / "phase0-frames5.png"
    rc, bench, log = run(
        [HOST_C, "--wasm", GUEST, "--page", PAGE, "--out", png5,
         "--frames", "5", "--bench"]
    )
    check(rc == 0, "--frames 5 exit 0", log[-1500:])
    check(log.count("[hn:os] frame.present #") == 5, "host accepted exactly 5 frames")
    check(all(f"guest: presented frame={i} " in log for i in range(5)),
          "guest presented frames 0..4")
    check("frames=5" in bench and "present_bytes=11520000" in bench,
          "bench: frames=5, present_bytes=11520000")
    check_guest_png(png5, 960, 600, "--frames 5")

    # ------------------------------------------------------------------ E
    section("E. --width 320 --height 200 (viewport ABI)")
    png320 = OUT / "phase0-320x200.png"
    rc, bench, log = run(
        [HOST_C, "--wasm", GUEST, "--page", PAGE, "--out", png320,
         "--width", "320", "--height", "200", "--bench"]
    )
    check(rc == 0, "320x200 run exit 0", log[-1500:])
    check("guest: hello from MoonBit wasm; now_ms=" in log and "viewport=320x200" in log,
          "guest viewport=320x200 from hn:os/app width()/height()")
    check(f"frame.present #1: 320x200 rgba=256000 bytes fnv=0x{frame320_fnv:016x} -> accepted" in log,
          "host accepted 320x200 frame; fnv matches expected")
    check_guest_png(png320, 320, 200, "320x200")

    # ------------------------------------------------------------------ F
    section("F. PPM output (.ppm extension)")
    ppm = OUT / "phase0.ppm"
    rc, _, log = run([HOST_C, "--wasm", GUEST, "--page", PAGE, "--out", ppm])
    check(rc == 0, "PPM run exit 0", log[-1000:])
    head = b"P6\n960 600\n255\n"
    check(ppm.exists() and ppm.read_bytes()[: len(head)] == head,
          "PPM header P6 960x600 255")
    check(ppm.exists() and len(ppm.read_bytes()) == len(head) + 960 * 600 * 3,
          "PPM size = header + 960*600*3")
    with Image.open(ppm) as img:
        img.load()
        errs = verify_guest(img, 960, 600)
    check(not errs, "PPM all pixels match guest formula", "; ".join(errs))

    # ------------------------------------------------------------------ G
    section("G. WASI stdout (println -> wasi_snapshot_preview1.fd_write)")
    wasi_out = OUT / "wasi-should-not-exist.png"
    rc, out, err = run(
        [HOST_C, "--wasm", WASI_PROBE, "--html", "<p>wasi</p>", "--out", wasi_out]
    )
    check("wasi_probe: stdout via wasi_snapshot_preview1.fd_write" in out,
          "guest println reached host stdout through WASI fd_write")
    check("wasi_probe: second line" in out, "second stdout line reached host")
    check(rc == 3, "no-frame guest exits 3 (distinct from trap/usage)", f"rc={rc}")
    check(not wasi_out.exists(), "no image written when guest presents no frame")

    # ------------------------------------------------------------------ H
    section("H. trap handling (C host + MoonBit native host)")
    trap_out = OUT / "trap-should-not-exist.png"
    for label, host in [("C host", HOST_C), ("MoonBit host", HOST_MB)]:
        rc, _, err = run(
            [host, "--wasm", TRAP, "--html", "<p>trap</p>", "--out", trap_out]
        )
        check(rc == 1, f"{label}: trap -> exit code 1 (rc={rc})")
        check("_start trapped (code=9)" in err and "wasm trap" in err and "unreachable" in err,
              f"{label}: trap reported with code + wasm backtrace")
        check(not trap_out.exists(), f"{label}: no image written on trap")

    # ------------------------------------------------------------------ I
    section("I. frame validation error codes (bad_frame guest)")
    bad_out = OUT / "bad-should-not-exist.png"
    rc, bench, log = run(
        [HOST_C, "--wasm", BAD_FRAME, "--html", "<p>bad</p>", "--out", bad_out,
         "--bench"]
    )
    check(rc == 3, "invalid-frame guest exits 3 (no accepted frame)")
    check("bad_frame: present(16,16) rc=-6" in log and "does not match viewport 960x600" in log,
          "wrong frame size -> -6 (viewport mismatch)")
    check("bad_frame: present(w,h,len=100) rc=-5" in log and "rgba_len mismatch" in log,
          "rgba_len != w*h*4 -> -5")
    check("bad_frame: present(0,0) rc=-5" in log and "bad dimensions 0x0" in log,
          "zero dimensions -> -5")
    check("present_errors=3" in bench and "frames=0" in bench,
          "bench: present_errors=3, frames=0")
    check(not bad_out.exists(), "no image written for rejected frames")

    # ------------------------------------------------------------------ J
    section("J. CLI usage / errors")
    rc, out, _ = run([HOST_C, "--help"])
    check(rc == 0 and "usage:" in out and "hn:os/frame.present" in out,
          "C host --help -> exit 0 + usage")
    rc, _, err = run([HOST_C, "--wasm", GUEST])
    check(rc == 2 and "exactly one of --page or --html" in err, "missing --page/--html -> exit 2")
    rc, _, err = run([HOST_C, "--wasm", GUEST, "--page", PAGE, "--html", "x"])
    check(rc == 2, "both --page and --html -> exit 2")
    rc, _, err = run([HOST_C, "--wasm", GUEST, "--page", PAGE, "--bogus"])
    check(rc == 2 and "unknown or incomplete option" in err, "unknown option -> exit 2")
    rc, _, err = run([HOST_C, "--wasm", GUEST, "--page", PAGE, "--width", "abc"])
    check(rc == 2, "non-numeric --width -> exit 2")
    rc, _, err = run([HOST_C, "--wasm", "/nonexistent/nope.wasm", "--html", "x"])
    check(rc == 1 and "wasm:" in err, "missing wasm file -> exit 1")
    rc, _, err = run([HOST_C, "--wasm", GUEST, "--page", "/nonexistent/page.html"])
    check(rc == 1 and "page:" in err, "missing page file -> exit 1")

    # ------------------------------------------------------------------ K
    section("K. wall-clock timeout (--frames 1000 --timeout-ms 250)")
    t0 = time.monotonic()
    to_png = OUT / "phase0-timeout.png"
    rc, bench, log = run(
        [HOST_C, "--wasm", GUEST, "--page", PAGE, "--out", to_png,
         "--frames", "1000", "--timeout-ms", "250", "--bench"]
    )
    wall_ms = (time.monotonic() - t0) * 1000
    check(rc == 0, "timeout run exit 0 (has valid frame)", log[-1500:])
    check("wall-clock budget 250 ms exceeded" in log, "host logged wall-clock budget hit")
    check("was hit" in log, "host summary notes timeout")
    check(200 <= wall_ms < 5000, f"run bounded by timeout (wall {wall_ms:.0f} ms)")
    check_guest_png(to_png, 960, 600, "timeout final frame")

    # ------------------------------------------------------------------ L
    section("L. engine placeholder (real engine wasm, default path resolution)")
    if not ENGINE.exists():
        skip(f"engine wasm not built at {ENGINE.relative_to(ROOT)}")
    else:
        eng_png = OUT / "engine-c.png"
        t0 = time.monotonic()
        rc, bench, log = run(
            [HOST_C, "--page", ENGINE_PAGE, "--out", eng_png,
             "--width", "640", "--height", "360", "--bench", "--verbose"]
        )
        eng_wall = (time.monotonic() - t0) * 1000
        check(rc == 0, "engine default --wasm resolution + 640x360 run exit 0", log[-2000:])
        check("engine/_build/wasm/release/build/cmd/engine/engine.wasm" in log,
              "default wasm path resolved to engine wasm (no --wasm flag)")
        check(f"page={ENGINE_PAGE}" in log and "viewport=640x360" in log,
              "engine page served; viewport=640x360")
        check("frame.present #1: 640x360 rgba=921600 bytes" in log,
              "engine frame 640x360 (921600 bytes) accepted")
        eng_page = ENGINE_PAGE.read_bytes()
        check(f"page={ENGINE_PAGE} ({len(eng_page)} bytes, fnv=0x{fnv1a64(eng_page):016x})" in log,
              "engine host page log matches showcase.html bytes/fnv")
        if "engine: page bytes=" in log:
            check(f"engine: page bytes={len(eng_page)}" in log,
                  "engine read same page bytes via hn:os/app.page")
        if 'app.asset("assets/card.ppm") -> ' in log:
            card = ROOT / "demos/pseudo3d/assets/card.ppm"
            check("demos/pseudo3d/assets/card.ppm" in log,
                  "engine read assets/card.ppm via hn:os/app.asset (resolved under app root)")
            check('app.asset("assets/card.ppm") -> ' in log and "demos/pseudo3d/assets/card.ppm" in log,
                  "host verbose trace: asset resolved relative to page dir")
        check(eng_png.exists(), "engine PNG written")
        if eng_png.exists():
            with Image.open(eng_png) as img:
                img.load()
                errs = verify_structure(img, 640, 360)
            check(not errs, "engine PNG 640x360 structure (opaque, non-flat gradient)",
                  "; ".join(errs))
        if HOST_MB.exists():
            eng_mb = OUT / "engine-mb.png"
            rc_mb, _, log_mb = run(
                [HOST_MB, "--page", ENGINE_PAGE, "--out", eng_mb,
                 "--width", "640", "--height", "360"]
            )
            check(rc_mb == 0, "MoonBit native host loads engine.wasm and runs (exit 0)")
            if eng_png.exists() and eng_mb.exists():
                check(eng_mb.read_bytes() == eng_png.read_bytes(),
                      "MoonBit host engine PNG byte-identical to C host PNG")
            if "engine: page bytes=" in log_mb:
                check(f"engine: page bytes={len(eng_page)}" in log_mb,
                      "MoonBit host: engine served page/asset")

        # default viewport 960x600 + default wasm path, no --width/--height
        eng_def = OUT / "engine-960x600.png"
        rc_def, _, log_def = run(
            [HOST_C, "--page", ENGINE_PAGE, "--out", eng_def]
        )
        check(rc_def == 0 and "viewport=960x600" in log_def,
              "engine with default CLI viewport 960x600 + default wasm path")
        if eng_def.exists():
            with Image.open(eng_def) as img:
                img.load()
                errs = verify_structure(img, 960, 600)
            check(not errs, "engine default PNG 960x600 structure", "; ".join(errs))
        print(f"  info engine wall={eng_wall:.1f} ms (C host, incl. process start)")

    # ------------------------------------------------------------------
    print(f"\n== RESULT: {passed} passed, {failed} failed, {skipped} skipped")
    if failed:
        print("FAILED")
        return 1
    print("PASS: Phase 0 host spike end-to-end checks")
    return 0


if __name__ == "__main__":
    sys.exit(main())
