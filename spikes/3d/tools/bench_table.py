#!/usr/bin/env python3
"""Merge bench_native_release.txt / bench_wasm_release.txt into a markdown table.
Usage: bench_table.py [out_dir]"""
import os, sys

def parse(path):
    rows = {}
    if not os.path.exists(path):
        return rows
    for line in open(path, encoding="utf-8"):
        if not line.startswith("CASE|"):
            continue
        f = line.rstrip("\n").split("|")
        if f[1] == "idx":
            continue
        idx = int(f[1])
        rows[idx] = {
            "name": f[2], "res": f[3], "tris": int(f[4]), "frames": int(f[5]),
            "avg_ms": float(f[7]), "fps": float(f[8]), "shaded": int(f[9]),
        }
    return rows

def main():
    d = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "out")
    nat = parse(os.path.join(d, "bench_native_release.txt"))
    wasm = parse(os.path.join(d, "bench_wasm_release.txt"))
    print("| # | case | res | tris/frame | native ms | native FPS | wasm ms | wasm FPS | pixels/frame |")
    print("|---|---|---|---:|---:|---:|---:|---:|---:|")
    for idx in sorted(set(nat) | set(wasm)):
        a = nat.get(idx, {})
        b = wasm.get(idx, {})
        name = a.get("name") or b.get("name", "?")
        res = a.get("res") or b.get("res", "?")
        tris = a.get("tris") or b.get("tris", 0)
        shaded = a.get("shaded") or b.get("shaded", 0)
        print(f"| {idx} | {name} | {res} | {tris} | {a.get('avg_ms', 0):.2f} | {a.get('fps', 0):.1f} | {b.get('avg_ms', 0):.2f} | {b.get('fps', 0):.1f} | {shaded} |")

if __name__ == "__main__":
    main()
