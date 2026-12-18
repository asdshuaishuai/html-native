#!/usr/bin/env python3
"""Generate PNG decoder test fixtures + expected pixels for engine/render/png_wbtest.mbt.

- Small synthetic PNGs (hand-built chunks, all filters 0-4, RGBA/RGB/gray/gray+alpha/palette,
  tRNS, multi-IDAT, malformed cases) are embedded as byte arrays.
- Real assets under examples/assets/ are verified against Pillow: size, sampled pixels and
  an FNV-1a 64-bit hash over the full RGBA output.
- Writes the generated blocks into engine/render/png_wbtest.mbt between markers:
    // >>> generated: fixtures (spikes/png/gen_fixtures.py)
    // <<< generated: fixtures
    // >>> generated: assets (spikes/png/gen_fixtures.py)
    // <<< generated: assets
  Run from repo root:  python3 spikes/png/gen_fixtures.py
"""
import os
import shutil
import struct
import subprocess
import sys
import zlib

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TEST_FILE = os.path.join(ROOT, "engine", "render", "png_wbtest.mbt")
ASSET_DIR = os.path.join(ROOT, "examples", "assets")

SIG = b"\x89PNG\r\n\x1a\n"


# ---------------------------------------------------------------- PNG building
def chunk(typ: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + typ + data + struct.pack(">I", zlib.crc32(typ + data) & 0xFFFFFFFF)


def paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def filt_row(ftype: int, data: bytes, prev, bpp: int) -> bytes:
    out = bytearray(len(data))
    for i, x in enumerate(data):
        a = data[i - bpp] if i >= bpp else 0
        b = prev[i] if prev is not None else 0
        c = prev[i - bpp] if (prev is not None and i >= bpp) else 0
        if ftype == 0:
            pred = 0
        elif ftype == 1:
            pred = a
        elif ftype == 2:
            pred = b
        elif ftype == 3:
            pred = (a + b) >> 1
        elif ftype == 4:
            pred = paeth(a, b, c)
        else:
            raise ValueError(ftype)
        out[i] = (x - pred) & 0xFF
    return bytes(out)


def scanlines(rows, filters, bpp):
    """rows: list of unfiltered row bytes; returns raw scanline bytes (filter byte + row)."""
    out = bytearray()
    prev = None
    for data, f in zip(rows, filters):
        out.append(f)
        out += filt_row(f, data, prev, bpp)
        prev = data
    return bytes(out)


def build_png(
    w,
    h,
    ct,
    rows_scan,
    *,
    palette=None,
    trns=None,
    idat_split=1,
    extra_before=b"",
    extra_after=b"",
    bit_depth=8,
    interlace=0,
    raw=None,
    comp_override=None,
):
    out = SIG
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, bit_depth, ct, 0, 0, interlace))
    if palette is not None:
        out += chunk(b"PLTE", bytes(palette))
    if trns is not None:
        out += chunk(b"tRNS", bytes(trns))
    out += extra_before
    if comp_override is None:
        if raw is None:
            raw = rows_scan
        comp = zlib.compress(raw, 9)
    else:
        comp = comp_override
    if idat_split > 1:
        step = max(1, len(comp) // idat_split)
        parts = [comp[i : i + step] for i in range(0, len(comp), step)]
    else:
        parts = [comp]
    for p in parts:
        out += chunk(b"IDAT", p)
    out += extra_after
    out += chunk(b"IEND", b"")
    return out


def rgba_rows(pixels, w):
    return [bytes(sum((list(p) for p in pixels[y * w : (y + 1) * w]), [])) for y in range(len(pixels) // w)]


def rgb_rows(pixels, w):
    return [bytes(sum((list(p[:3]) for p in pixels[y * w : (y + 1) * w]), [])) for y in range(len(pixels) // w)]


def gray_rows(grays, w):
    return [bytes(grays[y * w : (y + 1) * w]) for y in range(len(grays) // w)]


def flat(pixels):
    return [c for p in pixels for c in p]


# ---------------------------------------------------------------- fixture specs
def make_fixtures():
    """Returns list of (name, bytes, expected_pixels_or_None, note) and invalid-case bytes."""
    fx = []  # valid: (name, png, expected_rgba_flat)

    # 1) RGBA 8x5, each filter type used on one row. First row filter 0; rows 1-4: Sub/Up/Average/Paeth.
    W, H = 8, 5
    rgba = [
        (10, 20, 30, 255), (40, 50, 60, 128), (70, 80, 90, 0), (100, 110, 120, 255),
        (130, 140, 150, 64), (160, 170, 180, 200), (190, 200, 210, 255), (220, 230, 240, 1),
        (5, 250, 15, 255), (25, 240, 35, 200), (45, 230, 55, 100), (65, 220, 75, 50),
        (85, 210, 95, 255), (105, 200, 115, 128), (125, 190, 135, 0), (145, 180, 155, 255),
        (255, 0, 0, 255), (254, 1, 2, 255), (253, 2, 4, 255), (252, 3, 6, 255),
        (251, 4, 8, 255), (250, 5, 10, 255), (249, 6, 12, 255), (248, 7, 14, 255),
        (0, 0, 0, 0), (1, 1, 1, 1), (2, 2, 2, 2), (3, 3, 3, 3),
        (4, 4, 4, 4), (5, 5, 5, 5), (6, 6, 6, 6), (7, 7, 7, 7),
        (200, 100, 50, 255), (150, 75, 25, 192), (100, 50, 0, 128), (50, 25, 0, 64),
        (12, 34, 56, 78), (90, 123, 45, 67), (34, 56, 78, 90), (200, 210, 220, 230),
    ]
    rows = rgba_rows(rgba, W)
    png = build_png(W, H, 6, scanlines(rows, [0, 1, 2, 3, 4], 4))
    fx.append(("rgba_filters", png, flat(rgba)))

    # 2) RGB 5x4: row 0 Paeth (no prev row edge), row 1 Average, row 2 Sub, row 3 Up.
    W, H = 5, 4
    rgb = [
        (255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255), (0, 0, 0),
        (12, 34, 56), (78, 90, 123), (45, 67, 89), (200, 150, 100), (1, 2, 3),
        (250, 240, 230), (220, 210, 200), (190, 180, 170), (160, 150, 140), (130, 120, 110),
        (9, 99, 199), (8, 88, 188), (7, 77, 177), (6, 66, 166), (5, 55, 155),
    ]
    rows = rgb_rows(rgb, W)
    png = build_png(W, H, 2, scanlines(rows, [4, 3, 1, 2], 3))
    fx.append(("rgb_filters", png, flat([(r, g, b, 255) for (r, g, b) in rgb])))

    # 3) Gray 4x2: filter 0 then Average (bpp=1).
    grays = [0, 10, 20, 30, 100, 150, 200, 255]
    rows = gray_rows(grays, 4)
    png = build_png(4, 2, 0, scanlines(rows, [0, 3], 1))
    fx.append(("gray_basic", png, flat([(g, g, g, 255) for g in grays])))

    # 4) Gray+alpha 3x2: row 0 Paeth, row 1 Up (bpp=2).
    ga = [(10, 255), (20, 128), (30, 0), (40, 64), (200, 200), (250, 1)]
    rows = [bytes([v for p in ga[y * 3 : (y + 1) * 3] for v in p]) for y in range(2)]
    png = build_png(3, 2, 4, scanlines(rows, [4, 2], 2))
    fx.append(("gray_alpha", png, flat([(g, g, g, a) for (g, a) in ga])))

    # 5) Palette 5x2 with tRNS [0, 128]; filter 0 and Paeth (bpp=1).
    pal = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255)]
    idx = [0, 1, 2, 3, 1, 3, 2, 1, 0, 2]
    rows = [bytes(idx[y * 5 : (y + 1) * 5]) for y in range(2)]
    png = build_png(
        5, 2, 3, scanlines(rows, [0, 4], 1),
        palette=bytes(c for e in pal for c in e), trns=bytes([0, 128]),
    )
    exp = []
    for i in idx:
        r, g, b = pal[i]
        a = [0, 128][i] if i < 2 else 255
        exp.append((r, g, b, a))
    fx.append(("palette_trns", png, flat(exp)))

    # 6) Palette without tRNS (alpha default 255), 2x2, filter Sub.
    pal2 = [(9, 8, 7), (100, 110, 120), (200, 210, 220), (250, 240, 230)]
    idx2 = [0, 1, 2, 3]
    rows = [bytes(idx2[0:2]), bytes(idx2[2:4])]
    png = build_png(2, 2, 3, scanlines(rows, [1, 1], 1), palette=bytes(c for e in pal2 for c in e))
    fx.append(("palette_basic", png, flat([pal2[i] + (255,) for i in idx2])))

    # 7) RGB with tRNS: green (0,255,0) transparent.
    rgb_t = [(10, 20, 30), (0, 255, 0), (40, 50, 60), (0, 255, 0), (70, 80, 90), (1, 2, 3)]
    trns_rgb = bytes([0, 0, 0, 255, 0, 0])
    rows = rgb_rows(rgb_t, 3)
    png = build_png(3, 2, 2, scanlines(rows, [0, 1], 3), trns=trns_rgb)
    fx.append((
        "rgb_trns",
        png,
        flat([(r, g, b, 0 if (r, g, b) == (0, 255, 0) else 255) for (r, g, b) in rgb_t]),
    ))

    # 8) Gray with tRNS: gray=77 transparent.
    gray_t = [0, 77, 255, 77, 128, 77]
    rows = gray_rows(gray_t, 3)
    png = build_png(3, 2, 0, scanlines(rows, [2, 3], 1), trns=bytes([0, 77]))
    fx.append(("gray_trns", png, flat([(g, g, g, 0 if g == 77 else 255) for g in gray_t])))

    # 9) Multi-IDAT (compressed stream split into 4 chunks) + unknown ancillary chunk; Paeth filter.
    W, H = 8, 5
    rows = rgba_rows(rgba, W)
    png = build_png(
        W, H, 6, scanlines(rows, [0, 1, 2, 3, 4], 4), idat_split=4,
        extra_before=chunk(b"tEXt", b"Comment\x00fixture"),
        extra_after=chunk(b"abcd", b"ignored ancillary"),
    )
    fx.append(("multi_idat_ancillary", png, flat(rgba)))

    # 10) 1x1 RGBA (minimal), filter 0.
    png = build_png(1, 1, 6, scanlines([bytes([1, 2, 3, 4])], [0], 4))
    fx.append(("rgba_1x1", png, [1, 2, 3, 4]))

    # 11) Zero-length IDAT chunk ahead of the real IDAT (valid per PNG datastream rules).
    png = build_png(2, 1, 6, scanlines([bytes([9, 8, 7, 6, 5, 4, 3, 2])], [0], 4))
    # insert empty IDAT right after IHDR chunk (signature 8 + 25-byte IHDR chunk)
    ihdr_end = 8 + 12 + 13
    png = png[:ihdr_end] + chunk(b"IDAT", b"") + png[ihdr_end:]
    fx.append(("rgba_zero_idat", png, [9, 8, 7, 6, 5, 4, 3, 2]))

    return fx


def make_invalid():
    """Returns list of (name, bytes, note). All must decode to None."""
    inv = []
    # valid baseline for mutation
    W, H = 6, 4
    base = [
        (10 + 7 * x, 20 + 11 * y, 30 + 13 * (x + y), 255 - 9 * (x + y))
        for y in range(H)
        for x in range(W)
    ]
    rows = rgba_rows(base, W)
    good = build_png(W, H, 6, scanlines(rows, [0, 1, 2, 3], 4))

    inv.append(("empty", b"", "0 bytes"))
    inv.append(("garbage", b"not a png file at all, just some text bytes", "bad signature"))
    inv.append(("sig_only", SIG, "signature without chunks"))
    inv.append(("truncated", good[: len(good) // 2], "cut mid-file"))
    inv.append(("truncated_chunk", good[:-3], "cut inside IEND"))
    inv.append(("missing_iend", good[: good.index(b"IEND") - 4], "IEND removed"))

    # bad CRC on IDAT (flip last CRC byte of the first IDAT chunk)
    idat_pos = good.index(b"IDAT")
    idat_len = struct.unpack(">I", good[idat_pos - 4 : idat_pos])[0]
    crc_pos = idat_pos + 4 + idat_len
    bad_crc = bytearray(good)
    bad_crc[crc_pos] ^= 0x01
    inv.append(("bad_crc", bytes(bad_crc), "IDAT CRC mismatch"))

    # bad zlib stream: corrupt IDAT payload byte, keep CRC valid
    bad_z = bytearray(good)
    bad_z[idat_pos + 4 + 2] ^= 0xFF
    idat_end = idat_pos + 4 + idat_len
    bad_z[idat_end : idat_end + 4] = struct.pack(">I", zlib.crc32(bytes(bad_z[idat_pos : idat_end])) & 0xFFFFFFFF)
    inv.append(("bad_zlib", bytes(bad_z), "corrupt DEFLATE payload"))

    # bad Adler-32: recompute deflate with corrupted adler trailer
    comp = zlib.compress(scanlines(rows, [0, 1, 2, 3], 4), 9)
    bad_adler_comp = comp[:-1] + bytes([comp[-1] ^ 0x55])
    inv.append((
        "bad_adler",
        build_png(W, H, 6, b"", comp_override=bad_adler_comp),
        "zlib Adler-32 mismatch",
    ))

    # zlib stream truncated (chunk length/CRC valid; DEFLATE ends early) -> zlib Truncated
    comp_trunc = zlib.compress(scanlines(rows, [0, 1, 2, 3], 4), 9)[:-3]
    inv.append((
        "zlib_truncated",
        build_png(W, H, 6, b"", comp_override=comp_trunc),
        "zlib stream truncated",
    ))

    # bad filter type 5 on row 0 (valid zlib + CRC)
    raw_bad = bytes([5]) + rows[0] + scanlines(rows[1:], [0, 0, 0], 4)
    inv.append(("bad_filter", build_png(W, H, 6, b"", raw=raw_bad), "filter type 5"))

    # raw shorter than expected (one row missing)
    raw_short = scanlines(rows[:3], [0, 1, 2], 4)
    inv.append(("short_raw", build_png(W, H, 6, b"", raw=raw_short), "scanlines shorter than height"))

    # raw longer than expected (extra row)
    raw_long = scanlines(rows, [0, 1, 2, 3], 4) + bytes([0]) + rows[0]
    inv.append(("long_raw", build_png(W, H, 6, b"", raw=raw_long), "extra scanline data"))

    # interlaced (IHDR interlace=1) -> unsupported
    inv.append((
        "interlaced",
        build_png(W, H, 6, scanlines(rows, [0, 1, 2, 3], 4), interlace=1),
        "Adam7 interlaced unsupported",
    ))

    # 16-bit depth -> unsupported
    inv.append((
        "bit_depth_16",
        build_png(W, H, 6, scanlines(rows, [0, 1, 2, 3], 4), bit_depth=16),
        "16-bit depth unsupported",
    ))

    # unknown critical chunk (valid CRC) after IHDR
    inv.append((
        "unknown_critical",
        build_png(W, H, 6, scanlines(rows, [0, 1, 2, 3], 4), extra_before=chunk(b"ABCD", b"\x01\x02\x03")),
        "unknown critical chunk",
    ))

    # palette: missing PLTE
    idx = [0, 1, 2, 3, 0, 1, 2, 3]
    prows = [bytes(idx[:4]), bytes(idx[4:])]
    inv.append(("palette_missing_plte", build_png(4, 2, 3, scanlines(prows, [0, 0], 1)), "palette without PLTE"))

    # palette: index out of range
    pal = [(1, 2, 3), (4, 5, 6)]
    inv.append((
        "palette_index_oob",
        build_png(2, 1, 3, scanlines([bytes([0, 2])], [0], 1), palette=bytes(c for e in pal for c in e)),
        "palette index 2 >= 2 entries",
    ))

    # palette: tRNS longer than PLTE
    inv.append((
        "palette_trns_too_long",
        build_png(
            2, 1, 3, scanlines([bytes([0, 1])], [0], 1),
            palette=bytes(c for e in pal for c in e), trns=bytes([0, 1, 2]),
        ),
        "tRNS longer than palette",
    ))

    # tRNS with wrong length for gray (must be 2) / RGBA (forbidden)
    inv.append((
        "gray_trns_bad_len",
        build_png(2, 1, 0, scanlines([bytes([1, 2])], [0], 1), trns=bytes([0, 1, 2])),
        "gray tRNS length 3",
    ))
    inv.append((
        "rgba_with_trns",
        build_png(1, 1, 6, scanlines([bytes([1, 2, 3, 4])], [0], 4), trns=bytes([0, 1, 0, 2, 0, 3])),
        "tRNS forbidden for RGBA",
    ))

    # dimensions: 8193 > max dim
    big = build_png(8193, 1, 6, b"", raw=b"")
    inv.append(("dim_too_large", big, "width 8193 > 8192"))
    # dimensions: 8192x8192 RGBA raw = 268 MB > 64 MiB cap (rejected before inflate)
    big2 = build_png(8192, 8192, 6, b"", raw=b"")
    inv.append(("raw_too_large", big2, "8192x8192 RGBA raw > 64 MiB"))
    # output RGBA cap: 5000x5000 gray -> raw 25 MB (ok) but RGBA output 100 MB > 64 MiB
    out_big = build_png(5000, 5000, 0, b"", raw=b"")
    inv.append(("output_too_large", out_big, "5000x5000 gray RGBA output > 64 MiB"))
    # zero dimension
    inv.append(("dim_zero", build_png(0, 1, 6, b"", raw=b""), "width 0"))
    # IDAT before IHDR
    bad_order = SIG + chunk(b"IDAT", zlib.compress(b"\x00")) + chunk(b"IEND", b"")
    inv.append(("idat_before_ihdr", bad_order, "IDAT before IHDR"))
    # duplicate IHDR
    hdr = chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0))
    inv.append(("duplicate_ihdr", SIG + hdr + hdr + chunk(b"IDAT", zlib.compress(b"\x00\x01\x02\x03\x04")) + chunk(b"IEND", b""), "duplicate IHDR"))
    # no IDAT
    inv.append(("no_idat", SIG + hdr + chunk(b"IEND", b""), "IHDR+IEND without IDAT"))
    # trailing bytes after IEND are accepted by decoder (not in invalid list)
    return inv


# ---------------------------------------------------------------- asset expectations
def fnv1a64(data: bytes) -> int:
    h = 0xCBF29CE484222325
    for b in data:
        h ^= b
        h = (h * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h


def asset_cases():
    names = sorted(
        f for f in os.listdir(ASSET_DIR)
        if f.endswith(".png")
    )
    paths = [f"examples/assets/{n}" for n in names]
    # the 2048x2048 texture (referenced by miku/live2d assets)
    tex = "examples/assets/miku/miku_pro/runtime/miku_sample_t04.2048/texture_00.png"
    if os.path.exists(os.path.join(ROOT, tex)):
        paths.append(tex)
    cases = []
    for rel in paths:
        full = os.path.normpath(os.path.join(ROOT, rel))
        im = Image.open(full)
        mode = im.mode
        im = im.convert("RGBA")
        w, h = im.size
        data = im.tobytes()
        info = {
            "path": rel,
            "w": w,
            "h": h,
            "mode": mode,
            "file_size": os.path.getsize(full),
            "hash": fnv1a64(data),
            "samples": [],
        }
        # fixed sample coordinates
        coords = [
            (0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1),
            (w // 2, h // 2), (w // 3, h // 3), (2 * w // 3, 2 * h // 3),
            (w // 4, 3 * h // 4), (min(w - 1, 123), min(h - 1, 456)),
        ]
        seen = set()
        for x, y in coords:
            if (x, y) not in seen:
                seen.add((x, y))
                info["samples"].append((x, y) + im.getpixel((x, y)))
        # first partial-alpha pixel and first fully transparent pixel (if any)
        first_partial = None
        first_transparent = None
        for y in range(h):
            base = y * w * 4
            for x in range(w):
                a = data[base + x * 4 + 3]
                if a == 0 and first_transparent is None:
                    first_transparent = (x, y)
                elif 0 < a < 255 and first_partial is None:
                    first_partial = (x, y)
                if first_partial is not None and first_transparent is not None:
                    break
            if first_partial is not None and first_transparent is not None:
                break
        for p in (first_partial, first_transparent):
            if p is not None and p not in seen:
                seen.add(p)
                info["samples"].append((p[0], p[1]) + im.getpixel(p))
        cases.append(info)
    return cases


def gen_real_small_block() -> str:
    """Embed examples/assets/three-checker.png (478 B) so a real PNG is verified on every target."""
    rel = "examples/assets/three-checker.png"
    full = os.path.join(ROOT, rel)
    raw = open(full, "rb").read()
    im = Image.open(full).convert("RGBA")
    w, h = im.size
    data = im.tobytes()
    h64 = fnv1a64(data)
    samples = []
    for x, y in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1), (w // 2, h // 2), (w // 3, h // 3)]:
        samples.extend((x, y) + im.getpixel((x, y)))
    lines = [
        "// examples/assets/three-checker.png（478 B，真实 PNG；嵌入以便 wasm 测试也覆盖真实压缩流）",
        f"let png_real_small : Bytes = {mbt_bytes(raw)}",
        f"let png_real_small_w : Int = {w}",
        f"let png_real_small_h : Int = {h}",
        f"let png_real_small_hash : UInt64 = 0x{h64:016X}UL",
        f"let png_real_small_samples : FixedArray[Int] = {mbt_ints(samples)}",
    ]
    return "\n".join(lines)


# ---------------------------------------------------------------- MoonBit codegen
def mbt_bytes(bs: bytes) -> str:
    if len(bs) == 0:
        return 'b""'
    return "[" + ", ".join(f"0x{b:02X}" for b in bs) + "]"


def mbt_ints(xs) -> str:
    return "[" + ", ".join(str(x) for x in xs) + "]"


def gen_fixtures_block(fx):
    lines = []
    for name, png, exp in fx:
        lines.append(f"let png_fx_{name} : Bytes = {mbt_bytes(png)}")
        lines.append(f"let png_fx_{name}_px : FixedArray[Int] = {mbt_ints(exp)}")
        lines.append("")
    lines.append("let png_fixture_cases : Array[(String, Bytes, FixedArray[Int])] = [")
    for name, png, exp in fx:
        lines.append(f'  ("{name}", png_fx_{name}, png_fx_{name}_px),')
    lines.append("]")
    return "\n".join(lines)


def gen_assets_block(cases):
    lines = []
    lines.append("#cfg(any(target=\"native\", target=\"llvm\"))")
    lines.append("let png_asset_cases : FixedArray[PngAssetCase] = [")
    for c in cases:
        samples = []
        for s in c["samples"]:
            samples.extend(s)
        lines.append("  {")
        lines.append(f'    path: "{c["path"]}",')
        lines.append(f"    width: {c['w']},")
        lines.append(f"    height: {c['h']},")
        lines.append(f"    hash: 0x{c['hash']:016X}UL,")
        lines.append(f"    samples: {mbt_ints(samples)},")
        lines.append("  },")
    lines.append("]")
    return "\n".join(lines)


def replace_block(text, name, block):
    begin = f"// >>> generated: {name} (spikes/png/gen_fixtures.py)"
    end = f"// <<< generated: {name}"
    i = text.index(begin) + len(begin)
    j = text.index(end)
    return text[:i] + "\n" + block + "\n" + text[j:]


def main():
    fx = make_fixtures()
    inv = make_invalid()

    # Cross-check every valid fixture against Pillow so fixture construction is known-good.
    for name, png, exp in fx:
        import io
        im = Image.open(io.BytesIO(png)).convert("RGBA")
        got = list(im.tobytes())
        if got != exp:
            print(f"FIXTURE MISMATCH {name}: expected {exp[:16]} got {got[:16]}", file=sys.stderr)
            sys.exit(1)
    print(f"fixtures: {len(fx)} valid (all match Pillow), {len(inv)} invalid")

    cases = asset_cases()
    print(f"assets: {len(cases)} cases")
    for c in cases:
        print(f"  {c['path']}: {c['w']}x{c['h']} mode={c['mode']} {c['file_size']}B hash=0x{c['hash']:016X} samples={len(c['samples'])}")

    # Emit an include of invalid fixtures too: names, bytes, notes.
    inv_block = []
    for name, bs, note in inv:
        inv_block.append(f'  ("{name}", {mbt_bytes(bs)}, "{note}"),')
    inv_block = "let png_invalid_cases : Array[(String, Bytes, String)] = [\n" + "\n".join(inv_block) + "\n]"

    text = open(TEST_FILE, encoding="utf-8").read()
    text = replace_block(text, "fixtures", gen_fixtures_block(fx))
    text = replace_block(text, "invalid", inv_block)
    text = replace_block(text, "assets", gen_assets_block(cases))
    text = replace_block(text, "real_small", gen_real_small_block())
    open(TEST_FILE, "w", encoding="utf-8").write(text)
    print(f"updated {TEST_FILE}")
    # Keep the generated file moonfmt-clean without reformatting unrelated render sources.
    moonfmt = shutil.which("moonfmt") or os.path.expanduser("~/.moon/bin/moonfmt")
    if os.path.exists(moonfmt):
        subprocess.run([moonfmt, "-w", TEST_FILE], check=True)
        print("formatted png_wbtest.mbt with moonfmt")


if __name__ == "__main__":
    main()
