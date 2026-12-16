#!/usr/bin/env python3
"""Cold-start / RSS / frame-transfer benchmarks for the Phase 0 host spike.

Method:
  * Every measured sample is a FRESH host process (10 runs after 2 warmups).
  * Wall time is measured with Python perf_counter around the process launch
    (includes fork/exec + process startup + wasm JIT + run + PNG write).
  * Max RSS comes from `/usr/bin/time -l` ("maximum resident set size",
    bytes on macOS); `--help` runs measure the baseline host startup cost.
  * In-host breakdown (read/compile/instantiate/run/present/image/total) is
    parsed from the host's own `--bench` stdout.
  * OS page cache is warm (no cache dropping); JIT compilation is repeated in
    every process. Treat numbers as "fresh process, warm FS cache".

Output: human summary + spikes/phase0/out/bench.json.
"""

from __future__ import annotations

import json
import re
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPIKE = Path(__file__).resolve().parent
OUT = SPIKE / "out"
APP = SPIKE / "app"
PAGE = APP / "page.html"
WASM_DIR = SPIKE / "_build/wasm/release/build/cmd"
GUEST = WASM_DIR / "guest/guest.wasm"
HOST_C = ROOT / "host/build/hn-host"
HOST_MB = ROOT / "host/build/hn-host-mb"
ENGINE = ROOT / "engine/_build/wasm/release/build/cmd/engine/engine.wasm"
ENGINE_PAGE = ROOT / "demos/pseudo3d/showcase.html"
TIME_BIN = "/usr/bin/time"

BENCH_RE = re.compile(r"([a-z_]+)=([^\s]+)")


def parse_bench(stdout: str) -> dict:
    d: dict = {}
    for line in stdout.splitlines():
        if not line.startswith("[bench]"):
            continue
        for m in BENCH_RE.finditer(line):
            k, v = m.group(1), m.group(2)
            try:
                d[k] = int(v)
            except ValueError:
                try:
                    d[k] = float(v)
                except ValueError:
                    d[k] = v
    return d


def parse_time(stderr: str) -> tuple[float | None, int | None]:
    real = None
    rss = None
    for line in stderr.splitlines():
        m = re.match(r"\s*([\d.]+)\s+real\s+", line)
        if m:
            real = float(m.group(1))
        m = re.match(r"\s*(\d+)\s+maximum resident set size", line)
        if m:
            rss = int(m.group(1))
    return real, rss


def run_once(cmd: list) -> dict:
    full = [TIME_BIN, "-l", *[str(c) for c in cmd]]
    t0 = time.perf_counter()
    p = subprocess.run(full, cwd=str(ROOT), capture_output=True, text=True)
    wall_ms = (time.perf_counter() - t0) * 1000.0
    _, rss_bytes = parse_time(p.stderr)
    bench = parse_bench(p.stdout)
    return {
        "rc": p.returncode,
        "wall_ms": round(wall_ms, 3),
        "rss_bytes": rss_bytes,
        "bench": bench,
    }


def stats(values: list[float]) -> dict:
    vals = [v for v in values if v is not None]
    if not vals:
        return {}
    return {
        "n": len(vals),
        "mean": round(statistics.mean(vals), 3),
        "median": round(statistics.median(vals), 3),
        "min": round(min(vals), 3),
        "max": round(max(vals), 3),
    }


def mb(n: int | None) -> float | None:
    return None if n is None else round(n / (1024 * 1024), 2)


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    for p in [HOST_C, HOST_MB, GUEST]:
        if not p.exists():
            print(f"missing {p}; run host/build.sh and spikes/phase0/build.sh first", file=sys.stderr)
            return 2
    has_engine = ENGINE.exists() and ENGINE_PAGE.exists()

    configs = [
        ("c-host  + guest   960x600 PNG", 10, 2,
         [HOST_C, "--wasm", GUEST, "--page", PAGE, "--out", OUT / "bench-c-guest.png", "--bench"]),
        ("mb-host + guest   960x600 PNG", 10, 2,
         [HOST_MB, "--wasm", GUEST, "--page", PAGE, "--out", OUT / "bench-mb-guest.png", "--bench"]),
        ("c-host  + guest   960x600 PPM", 10, 2,
         [HOST_C, "--wasm", GUEST, "--page", PAGE, "--out", OUT / "bench-c-guest.ppm", "--bench"]),
        ("c-host  + guest   960x600 x30f", 5, 1,
         [HOST_C, "--wasm", GUEST, "--page", PAGE, "--frames", "30",
          "--out", OUT / "bench-c-guest-30f.png", "--bench"]),
    ]
    if has_engine:
        configs += [
            ("c-host  + engine  640x360 PNG", 10, 2,
             [HOST_C, "--page", ENGINE_PAGE, "--out", OUT / "bench-c-engine.png",
              "--width", "640", "--height", "360", "--bench"]),
            ("mb-host + engine  640x360 PNG", 10, 2,
             [HOST_MB, "--page", ENGINE_PAGE, "--out", OUT / "bench-mb-engine.png",
              "--width", "640", "--height", "360", "--bench"]),
        ]
    configs += [
        ("c-host  --help (startup baseline)", 10, 2, [HOST_C, "--help"]),
        ("mb-host --help (startup baseline)", 10, 2, [HOST_MB, "--help"]),
    ]

    results = []
    print("== bench (fresh process per run; warm FS cache; 1-2 warmups discarded)\n")
    for name, runs, warmups, cmd in configs:
        for _ in range(warmups):
            run_once(cmd)
        samples = []
        for _ in range(runs):
            s = run_once(cmd)
            if s["rc"] != 0:
                print(f"FAIL {name}: exit {s['rc']}; stderr tail:\n{s}", file=sys.stderr)
                return 1
            samples.append(s)
        bench_keys = sorted({k for s in samples for k in s["bench"]})
        summary = {
            "name": name,
            "runs": runs,
            "cmd": [str(c) for c in cmd],
            "wall_ms": stats([s["wall_ms"] for s in samples]),
            "rss_mb": stats([mb(s["rss_bytes"]) for s in samples]),
            "bench": {
                k: stats([
                    float(s["bench"][k])
                    for s in samples
                    if k in s["bench"] and isinstance(s["bench"][k], (int, float))
                ])
                for k in bench_keys
            },
            "samples": samples,
        }
        results.append(summary)

        b = summary["bench"]
        w = summary["wall_ms"]
        r = summary["rss_mb"]
        print(f"-- {name}  (n={runs})")
        print(f"   wall_ms : median {w['median']:.2f}  mean {w['mean']:.2f}  min {w['min']:.2f}  max {w['max']:.2f}")
        if "total_ms" in b and b["total_ms"]:
            t = b["total_ms"]
            print(f"   in-host : total {t['median']:.2f}  compile {b.get('compile_ms', {}).get('median', 0):.2f}"
                  f"  instantiate {b.get('instantiate_ms', {}).get('median', 0):.2f}"
                  f"  run {b.get('run_ms', {}).get('median', 0):.2f}"
                  f"  image {b.get('image_ms', {}).get('median', 0):.2f} ms (medians)")
            if "present_copy_ms" in b:
                pc = b["present_copy_ms"]["median"]
                frames = b.get("frames", {}).get("median", 1)
                pb = b.get("present_bytes", {}).get("median", 0)
                print(f"   present : copy {pc:.2f} ms total, avg {pc / frames:.3f} ms/frame, "
                      f"{pb / (1024 * 1024):.2f} MiB total ({pb / frames / 1e6:.2f} MB/frame)")
            if b.get("frames", {}).get("median", 1) > 1:
                f = b["frames"]["median"]
                print(f"   per-frame: run {b['run_ms']['median'] / f:.3f} ms, present {b['present_copy_ms']['median'] / f:.3f} ms"
                      f"  ({b.get('present_bytes', {}).get('median', 0) / (1024 * 1024):.1f} MiB total, {f:.0f} frames)")
        if r:
            print(f"   max RSS : median {r['median']:.2f} MiB  mean {r['mean']:.2f}  min {r['min']:.2f}  max {r['max']:.2f}")
        print()

    sizes = {}
    files = {
        "guest.wasm": GUEST,
        "bad_frame.wasm": WASM_DIR / "bad_frame/bad_frame.wasm",
        "trap.wasm": WASM_DIR / "trap/trap.wasm",
        "wasi_probe.wasm": WASM_DIR / "wasi_probe/wasi_probe.wasm",
        "hn-host (C, static libwasmtime)": HOST_C,
        "hn-host-mb (MoonBit native)": HOST_MB,
        "phase0.png (960x600 RGBA PNG)": OUT / "bench-c-guest.png",
        "phase0.ppm (960x600 P6 PPM)": OUT / "bench-c-guest.ppm",
        "engine.wasm": ENGINE,
        "engine.png (640x360 RGBA PNG)": OUT / "bench-c-engine.png",
    }
    print("== artifact sizes")
    for label, path in files.items():
        if path.exists():
            n = path.stat().st_size
            sizes[label] = n
            print(f"   {label:36s} {n:>10,d} bytes  ({n / (1024 * 1024):6.2f} MiB)")
    print()

    out_json = OUT / "bench.json"
    out_json.write_text(json.dumps({
        "method": {
            "fresh_process": True,
            "warmups_discarded": "1-2 per config",
            "os_page_cache": "warm (not dropped)",
            "wall": "python perf_counter around /usr/bin/time -l host ...",
            "rss": "/usr/bin/time -l maximum resident set size (macOS bytes)",
            "in_host": "host --bench stdout",
        },
        "sizes": sizes,
        "results": results,
    }, indent=2))
    print(f"wrote {out_json.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
