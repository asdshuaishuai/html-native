#!/usr/bin/env python3
"""Verify a frame written by host/hn-host for the Phase 0 spike guest.

The guest (spikes/phase0/cmd/guest/main.mbt render_frame) paints:
  background: r = x*255/(w-1), g = y*255/(h-1), b = 96, a = 255  (integer div)
  rect [w/8, w/8+w/4) x [h/8, h/8+h/4): r=255, g=200, b=40, a=255
The engine placeholder (engine/cmd/engine/main.mbt) uses x*255/w instead, so
for arbitrary engine output pass --mode structure (size/alpha/non-uniform check).

Usage:
  verify_png.py out.png --width 960 --height 600 [--mode guest|structure]
"""

import argparse
import hashlib
import sys

from PIL import Image


def expected_guest_frame(w: int, h: int) -> bytes:
    rx0, ry0 = w // 8, h // 8
    rx1, ry1 = rx0 + w // 4, ry0 + h // 4
    buf = bytearray(w * h * 4)
    for y in range(h):
        for x in range(w):
            i = (y * w + x) * 4
            if rx0 <= x < rx1 and ry0 <= y < ry1:
                r, g, b = 255, 200, 40
            else:
                r = (x * 255) // (w - 1)
                g = (y * 255) // (h - 1)
                b = 96
            buf[i] = r
            buf[i + 1] = g
            buf[i + 2] = b
            buf[i + 3] = 255
    return bytes(buf)


def verify_guest(img: Image.Image, w: int, h: int) -> list[str]:
    errs = []
    if img.size != (w, h):
        errs.append(f"size {img.size} != expected {(w, h)}")
        return errs
    if img.mode not in ("RGBA", "RGB"):
        errs.append(f"mode {img.mode} not in RGBA/RGB")
        return errs
    got = img.convert("RGBA").tobytes()
    exp = expected_guest_frame(w, h)
    if got == exp:
        return errs
    # Locate the first mismatching pixel for a useful report.
    for y in range(h):
        for x in range(w):
            i = (y * w + x) * 4
            if got[i : i + 4] != exp[i : i + 4]:
                errs.append(
                    f"first pixel mismatch at ({x},{y}): got {tuple(got[i:i+4])} "
                    f"expected {tuple(exp[i:i+4])}"
                )
                return errs
    errs.append("frames differ in length")
    return errs


def verify_structure(img: Image.Image, w: int, h: int) -> list[str]:
    errs = []
    if img.size != (w, h):
        errs.append(f"size {img.size} != expected {(w, h)}")
        return errs
    if img.mode not in ("RGBA", "RGB"):
        errs.append(f"mode {img.mode} not in RGBA/RGB")
        return errs
    px = img.convert("RGBA").tobytes()
    alphas = px[3::4]
    if any(a != 255 for a in alphas):
        errs.append("frame is not fully opaque (alpha != 255)")
    # Not a flat colour: corners + centre should differ.
    pts = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1), (w // 2, h // 2)]
    cols = {px[(y * w + x) * 4 : (y * w + x) * 4 + 3] for x, y in pts}
    if len(cols) < 3:
        errs.append(f"frame looks flat/nearly flat: sampled colors={cols}")
    return errs


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("png")
    ap.add_argument("--width", type=int, required=True)
    ap.add_argument("--height", type=int, required=True)
    ap.add_argument("--mode", choices=["guest", "structure"], default="guest")
    args = ap.parse_args()
    img = Image.open(args.png)
    img.load()
    errs = (
        verify_guest(img, args.width, args.height)
        if args.mode == "guest"
        else verify_structure(img, args.width, args.height)
    )
    raw = img.convert("RGBA").tobytes()
    print(
        f"verify: {args.png} {img.size[0]}x{img.size[1]} mode={img.mode} "
        f"sha256={hashlib.sha256(raw).hexdigest()[:16]} "
        f"rgba_bytes={len(raw)}"
    )
    if errs:
        for e in errs:
            print(f"verify: FAIL: {e}", file=sys.stderr)
        return 1
    print(f"verify: OK ({args.mode}: all {img.size[0] * img.size[1]} pixels match)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
