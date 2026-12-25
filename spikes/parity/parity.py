#!/usr/bin/env python3
"""spikes/parity/parity.py — M2 C99 静态对等：golden 生成 + 新引擎渲染 + 像素 diff + REPORT.md

由 run_parity.sh 调用（也可直接运行；cwd 建议仓库根）。
设计口径（详见 README.md）：
  * C99 oracle: dist/hncore-macos-arm64 render <page> <raw.png> W H（HN_CLOCK=0, HN_RENDER_SCALE=1）
  * golden: C99 原尺寸输出经 Pillow 无损重压（逐像素一致），每例渲染两次校验可复现
  * 新引擎: host/build/hn-host --page ... --app-root ... --wasm ... --out ... --width ... --height ...
  * 判定: 通道差 > pixel-threshold 的像素占比；pass/partial 阈值可配；region 作为 partial 例主指标
"""
from __future__ import annotations

import argparse
import csv
import datetime
import hashlib
import os
import re
import shlex
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

import numpy as np
from PIL import Image, ImageDraw

PARITY_DIR = Path(__file__).resolve().parent
DEFAULT_ROOT = PARITY_DIR.parents[1]
MANIFEST = PARITY_DIR / "manifest.tsv"
GOLDEN_DIR = PARITY_DIR / "golden"
OUT_DIR = PARITY_DIR / "out"
RAW_DIR = OUT_DIR / "raw"
REPORT = Path(os.environ.get("HN_PARITY_REPORT", str(PARITY_DIR / "REPORT.md")))
PROVENANCE = GOLDEN_DIR / "provenance.tsv"
SHA256SUMS = GOLDEN_DIR / "SHA256SUMS"

CATEGORIES = ("core", "partial", "contrast")
GOLDEN_WARN_BYTES = 3 * 1024 * 1024

ENV = {
    "HN_CLOCK": "0",          # C99: 所有动画/媒体推进到 t=0；新引擎当前不读，保留同口径
    "HN_RENDER_SCALE": "1",   # C99: 离屏 1x（默认即 1x；显式钉死）
}


# --------------------------------------------------------------------------- #
# 基础工具
# --------------------------------------------------------------------------- #
@dataclass
class Case:
    name: str
    page: str
    width: str
    height: str
    app_root: str
    category: str
    region: Optional[tuple]
    region_label: str
    deps: list
    features: str
    known_gaps: str
    w: int = 0
    h: int = 0
    size_source: str = ""
    size_note: str = ""


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def rel(root: Path, path: Path) -> str:
    try:
        return str(path.resolve().relative_to(root.resolve()))
    except ValueError:
        return str(path)


def resolve_path(root: Path, value: str) -> Path:
    p = Path(value).expanduser()
    if not p.is_absolute():
        p = root / p
    return p.resolve()


def base_env() -> dict:
    env = dict(os.environ)
    env.update(ENV)
    return env


def fmt_pct(r: Optional[float]) -> str:
    return "—" if r is None else f"{r * 100:.2f}%"


def fmt_bbox(bbox) -> str:
    if not bbox:
        return "—"
    x0, y0, x1, y1 = bbox
    return f"{x0},{y0}–{x1},{y1}"


def load_rgba(path: Path) -> Image.Image:
    im = Image.open(path)
    im.load()
    return im.convert("RGBA")


def pixel_sha(im: Image.Image) -> str:
    return sha256_bytes(im.convert("RGBA").tobytes())


# --------------------------------------------------------------------------- #
# manifest / 尺寸
# --------------------------------------------------------------------------- #
META_WINDOW_RE = re.compile(
    r'<meta\s+name=["\']hn-window["\']\s+content=["\']([^"\']+)["\']', re.I
)


def meta_window(html: str):
    m = META_WINDOW_RE.search(html)
    if not m:
        return None
    mm = re.search(r"(\d+)\s*[xX]\s*(\d+)", m.group(1))
    if not mm:
        return None
    return int(mm.group(1)), int(mm.group(2))


def load_manifest(root: Path, only: Optional[str] = None) -> list[Case]:
    lines = [ln for ln in read_text(MANIFEST).splitlines() if ln.strip() and not ln.lstrip().startswith("#")]
    reader = csv.DictReader(lines, delimiter="\t")
    cases: list[Case] = []
    for row in reader:
        name = (row.get("name") or "").strip()
        if not name:
            continue
        cat = (row.get("category") or "").strip()
        if cat not in CATEGORIES:
            raise SystemExit(f"manifest: {name}: 未知 category={cat!r}（应为 {CATEGORIES}）")
        reg_raw = (row.get("region") or "-").strip()
        region = None
        if reg_raw and reg_raw != "-":
            parts = [p.strip() for p in reg_raw.split(",")]
            if len(parts) != 4:
                raise SystemExit(f"manifest: {name}: region 应为 x,y,w,h，得到 {reg_raw!r}")
            region = tuple(int(p) for p in parts)
        c = Case(
            name=name,
            page=(row.get("page") or "").strip(),
            width=(row.get("width") or "").strip(),
            height=(row.get("height") or "").strip(),
            app_root=(row.get("app_root") or "default").strip() or "default",
            category=cat,
            region=region,
            region_label=(row.get("region_label") or "").strip() or "region",
            deps=[d.strip() for d in (row.get("deps") or "").split(",") if d.strip()],
            features=(row.get("features") or "").strip(),
            known_gaps=(row.get("known_gaps") or "").strip(),
        )
        if not (root / c.page).is_file():
            raise SystemExit(f"manifest: {name}: 页面不存在 {c.page}")
        cases.append(c)

    names = set()
    for c in cases:
        if c.name in names:
            raise SystemExit(f"manifest: 重名 {c.name}")
        names.add(c.name)

    if only:
        want = [x.strip() for x in only.split(",") if x.strip()]
        unknown = [x for x in want if x not in names]
        if unknown:
            raise SystemExit(f"--only: 未知示例 {', '.join(unknown)}（可选: {', '.join(c.name for c in cases)}）")
        cases = [c for c in cases if c.name in set(want)]

    for c in cases:
        html = read_text(root / c.page)
        mw = meta_window(html)
        if c.width == "meta" or c.height == "meta":
            if not mw:
                raise SystemExit(f"manifest: {c.name}: 声明 meta 尺寸但页面无 <meta name=hn-window>")
            c.w, c.h = mw
            c.size_source = "meta hn-window"
        else:
            try:
                c.w, c.h = int(c.width), int(c.height)
            except ValueError:
                raise SystemExit(f"manifest: {c.name}: width/height 应为整数或 meta，得到 {c.width!r}/{c.height!r}")
            c.size_source = "explicit"
            if mw and mw != (c.w, c.h):
                c.size_note = f"页面 hn-window={mw[0]}x{mw[1]} 与显式 {c.w}x{c.h} 不同（本脚本按显式尺寸）"
    return cases


def app_root_for(root: Path, case: Case, default_app_root: str) -> tuple[Path, str]:
    raw = case.app_root if case.app_root != "default" else default_app_root
    p = resolve_path(root, raw)
    show = rel(root, p) if raw not in (".", "") else "."
    return p, show


# --------------------------------------------------------------------------- #
# golden 生成（C99 oracle）
# --------------------------------------------------------------------------- #
def load_provenance(path: Path) -> dict:
    out = {}
    if not path.is_file():
        return out
    lines = [ln for ln in read_text(path).splitlines() if ln.strip() and not ln.startswith("#")]
    for row in csv.DictReader(lines, delimiter="\t"):
        if row.get("name"):
            out[row["name"]] = dict(row)
    return out


def write_provenance(path: Path, prov: dict, order: list[str]):
    cols = [
        "name", "page", "width", "height", "raw_png_sha256", "raw_bytes",
        "pixel_sha256", "golden_file_sha256", "golden_bytes", "deterministic",
    ]
    names = [n for n in order if n in prov] + sorted(n for n in prov if n not in order)
    with path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=cols, delimiter="\t", extrasaction="ignore")
        w.writeheader()
        for n in names:
            w.writerow({k: prov[n].get(k, "") for k in cols})


def write_sha256sums():
    lines = []
    for p in sorted(GOLDEN_DIR.glob("*.png")):
        lines.append(f"{sha256_file(p)}  {p.name}")
    SHA256SUMS.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")


def generate_goldens(root: Path, cases: list[Case], args) -> tuple[bool, dict]:
    oracle = resolve_path(root, args.oracle)
    if not oracle.is_file():
        print(f"[parity] 错误: C99 oracle 不存在: {oracle}", file=sys.stderr)
        print("         默认 dist/hncore-macos-arm64；用 --oracle 或 HN_ORACLE 指定另一个 C99 headless 渲染器。", file=sys.stderr)
        return False, {}
    GOLDEN_DIR.mkdir(parents=True, exist_ok=True)
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    env = base_env()
    prov = load_provenance(PROVENANCE)
    all_ok = True
    results = {}
    print(f"[golden] oracle={rel(root, oracle)}  HN_CLOCK={ENV['HN_CLOCK']} HN_RENDER_SCALE={ENV['HN_RENDER_SCALE']}")
    for c in cases:
        raw1 = RAW_DIR / f"{c.name}.png"
        raw2 = RAW_DIR / f"{c.name}.run2.png"
        raw1_disp = rel(root, raw1)
        raw2_disp = rel(root, raw2)
        cmd1 = [str(oracle), "render", c.page, raw1_disp, str(c.w), str(c.h)]
        cmd2 = [str(oracle), "render", c.page, raw2_disp, str(c.w), str(c.h)]
        t0 = time.time()
        p1 = subprocess.run(cmd1, cwd=str(root), env=env, capture_output=True, text=True)
        p2 = subprocess.run(cmd2, cwd=str(root), env=env, capture_output=True, text=True)
        elapsed = time.time() - t0
        if p1.returncode != 0 or not raw1.is_file():
            err = (p1.stderr or p1.stdout or "").strip().splitlines()[-3:]
            print(f"[golden] FAIL  {c.name}: C99 render rc={p1.returncode} {err}")
            results[c.name] = {"error": f"C99 render rc={p1.returncode}: {' | '.join(err)}"}
            all_ok = False
            continue
        if p2.returncode != 0 or not raw2.is_file():
            err = (p2.stderr or p2.stdout or "").strip().splitlines()[-3:]
            print(f"[golden] FAIL  {c.name}: 第二次 C99 render rc={p2.returncode} {err}")
            results[c.name] = {"error": f"第二次 C99 render 失败 rc={p2.returncode}: {' | '.join(err)}"}
            all_ok = False
            continue

        raw_bytes = raw1.read_bytes()
        raw_det = raw_bytes == raw2.read_bytes()
        try:
            im1 = load_rgba(raw1)
            im2 = load_rgba(raw2)
        except Exception as e:  # noqa: BLE001
            print(f"[golden] FAIL  {c.name}: 读取 C99 PNG 失败: {e}")
            results[c.name] = {"error": f"读取 C99 PNG 失败: {e}"}
            all_ok = False
            continue
        px1, px2 = pixel_sha(im1), pixel_sha(im2)
        if raw_det:
            deterministic = "yes"
        elif px1 == px2:
            deterministic = "pixels-only"
        else:
            deterministic = "NO"
            all_ok = False
        if deterministic == "NO":
            print(f"[golden] WARN  {c.name}: 两次 C99 渲染像素不一致（非确定性），保留 run1 作为 golden")

        golden = GOLDEN_DIR / f"{c.name}.png"
        tmp = GOLDEN_DIR / f".{c.name}.tmp.png"
        im1.save(tmp, optimize=True, compress_level=9)
        chk = load_rgba(tmp)
        if chk.size != im1.size or pixel_sha(chk) != px1:
            tmp.unlink(missing_ok=True)
            print(f"[golden] FAIL  {c.name}: 无损重压校验失败（像素发生变化）")
            results[c.name] = {"error": "无损重压校验失败"}
            all_ok = False
            continue

        existing_px = pixel_sha(load_rgba(golden)) if golden.is_file() else None
        if existing_px == px1:
            tmp.unlink(missing_ok=True)
            action = "unchanged"
        else:
            action = "updated" if golden.is_file() else "created"
            os.replace(tmp, golden)

        golden_bytes = golden.stat().st_size
        raw_bytes_n = len(raw_bytes)
        golden_sha = sha256_file(golden)
        final_px = pixel_sha(load_rgba(golden))
        if final_px != px1:
            print(f"[golden] FAIL  {c.name}: golden 落盘后像素与 C99 输出不一致")
            results[c.name] = {"error": "golden 落盘后像素不一致"}
            all_ok = False
            continue

        prov[c.name] = {
            "name": c.name, "page": c.page, "width": c.w, "height": c.h,
            "raw_png_sha256": sha256_bytes(raw_bytes), "raw_bytes": raw_bytes_n,
            "pixel_sha256": px1, "golden_file_sha256": golden_sha,
            "golden_bytes": golden_bytes, "deterministic": deterministic,
        }
        results[c.name] = dict(prov[c.name], action=action, elapsed=elapsed)
        print(
            f"[golden] {action:9s} {c.name:12s} {c.w}x{c.h}  "
            f"raw={raw_bytes_n // 1024:5d}KB -> golden={golden_bytes // 1024:4d}KB  "
            f"deterministic={deterministic}"
        )
        raw2.unlink(missing_ok=True)

    order = [c.name for c in load_manifest(root)]
    write_provenance(PROVENANCE, prov, order)
    write_sha256sums()
    total = sum(p.stat().st_size for p in GOLDEN_DIR.glob("*.png"))
    print(f"[golden] {len(list(GOLDEN_DIR.glob('*.png')))} 张 golden，共 {total / 1024:.0f} KB（限制 {GOLDEN_WARN_BYTES // (1024 * 1024)} MB）")
    if total > GOLDEN_WARN_BYTES:
        print(f"[golden] WARN: golden 总大小超过 {GOLDEN_WARN_BYTES // (1024 * 1024)} MB，考虑裁剪示例或缩图（需同步改对比口径）")
    return all_ok, results


# --------------------------------------------------------------------------- #
# 像素 diff / SSIM
# --------------------------------------------------------------------------- #
def _box_mean(a: np.ndarray, win: int) -> np.ndarray:
    c = np.cumsum(np.cumsum(a, axis=0), axis=1)
    c = np.pad(c, ((1, 0), (1, 0)), mode="constant")
    return (c[win:, win:] - c[:-win, win:] - c[win:, :-win] + c[:-win, :-win]) / float(win * win)


def ssim_gray(a_rgba: np.ndarray, b_rgba: np.ndarray, win: int = 8) -> Optional[float]:
    """灰度 SSIM（8x8 均匀窗，自实现，不依赖 scipy/skimage）。RGB 亮度，忽略 alpha。"""
    a = a_rgba[..., :3].astype(np.float64)
    b = b_rgba[..., :3].astype(np.float64)
    la = 0.299 * a[..., 0] + 0.587 * a[..., 1] + 0.114 * a[..., 2]
    lb = 0.299 * b[..., 0] + 0.587 * b[..., 1] + 0.114 * b[..., 2]
    h, w = la.shape
    ww = min(win, h, w)
    if ww < 2:
        return 1.0 if np.array_equal(la, lb) else 0.0
    mu1 = _box_mean(la, ww)
    mu2 = _box_mean(lb, ww)
    s1 = np.maximum(_box_mean(la * la, ww) - mu1 * mu1, 0.0)
    s2 = np.maximum(_box_mean(lb * lb, ww) - mu2 * mu2, 0.0)
    s12 = _box_mean(la * lb, ww) - mu1 * mu2
    c1 = (0.01 * 255.0) ** 2
    c2 = (0.03 * 255.0) ** 2
    smap = ((2 * mu1 * mu2 + c1) * (2 * s12 + c2)) / (
        (mu1 * mu1 + mu2 * mu2 + c1) * (s1 + s2 + c2)
    )
    return float(smap.mean())


def patch_metrics(a_rgba: np.ndarray, b_rgba: np.ndarray, thr: int) -> dict:
    """a/b: HxWx4 uint8。通道差最大值 > thr 视为差异像素。"""
    a = a_rgba.astype(np.int16)
    b = b_rgba.astype(np.int16)
    d = np.abs(a - b)
    delta = d.max(axis=2)
    mask = delta > thr
    total = int(delta.size)
    count = int(mask.sum())
    bbox = None
    if count:
        ys, xs = np.where(mask)
        bbox = (int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1)
    return {
        "pixels": total,
        "diff_pixels": count,
        "diff_ratio": (count / total) if total else 0.0,
        "max_diff": int(delta.max()) if total else 0,
        "mean_abs_diff": float(d.mean()) if total else 0.0,
        "ssim": ssim_gray(a_rgba, b_rgba),
        "bbox": bbox,
        "mask": mask,
        "delta": delta,
    }


def compare_images(golden_path: Path, new_path: Path, thr: int, case: Case) -> dict:
    g_im = load_rgba(golden_path)
    n_im = load_rgba(new_path)
    out = {
        "size_mismatch": g_im.size != n_im.size,
        "golden_size": g_im.size,
        "new_size": n_im.size,
        "full": None,
        "primary": None,
        "primary_label": "全页",
        "regions": [],
    }
    if out["size_mismatch"]:
        return out
    ga = np.asarray(g_im)
    na = np.asarray(n_im)
    full = patch_metrics(ga, na, thr)
    out["full"] = full
    out["primary"] = full
    if case.region:
        x, y, w, h = case.region
        if x < 0 or y < 0 or x + w > g_im.size[0] or y + h > g_im.size[1]:
            raise ValueError(f"region {case.region} 超出图像 {g_im.size}")
        reg = patch_metrics(ga[y:y + h, x:x + w], na[y:y + h, x:x + w], thr)
        out["regions"].append({"label": case.region_label, "region": case.region, "metrics": reg})
        out["primary"] = reg
        out["primary_label"] = case.region_label
    return out


# --------------------------------------------------------------------------- #
# 分类
# --------------------------------------------------------------------------- #
def classify(case: Case, cmp: dict, args) -> tuple[str, str]:
    p_t, part_t = args.pass_threshold, args.partial_threshold
    if cmp is None:
        return "ERROR", "对比未执行"
    if cmp.get("size_mismatch"):
        msg = f"尺寸不一致: golden {cmp['golden_size'][0]}x{cmp['golden_size'][1]} vs new {cmp['new_size'][0]}x{cmp['new_size'][1]}"
        return ("UNSUPPORTED" if case.category == "contrast" else "FAIL"), msg
    full = cmp["full"]
    primary = cmp["primary"]
    fr = full["diff_ratio"]
    pr = primary["diff_ratio"]
    plabel = cmp["primary_label"]
    is_region = cmp["primary"] is not full

    if case.category == "core":
        if pr <= p_t:
            return "PASS", f"主指标（{plabel}）差异率 {fmt_pct(pr)} ≤ 通过阈值 {fmt_pct(p_t)}；尺寸一致"
        if pr <= part_t:
            return "PARTIAL", f"主指标（{plabel}）差异率 {fmt_pct(pr)} 介于通过阈值 {fmt_pct(p_t)} 与部分阈值 {fmt_pct(part_t)} 之间"
        return "FAIL", f"主指标（{plabel}）差异率 {fmt_pct(pr)} > 部分阈值 {fmt_pct(part_t)}"

    if case.category == "partial":
        if fr <= p_t:
            return "PASS", f"全页差异率 {fmt_pct(fr)} ≤ 通过阈值 {fmt_pct(p_t)}（预期不支持区也未造成超阈值差异）"
        if is_region:
            if pr <= p_t:
                return "PARTIAL", (
                    f"预期不支持区（GIF/Lottie）导致全页差异率 {fmt_pct(fr)}；"
                    f"主区域「{plabel}」差异率 {fmt_pct(pr)} ≤ 通过阈值 {fmt_pct(p_t)}"
                )
            if pr <= part_t:
                return "PARTIAL", (
                    f"全页差异率 {fmt_pct(fr)}；主区域「{plabel}」差异率 {fmt_pct(pr)} 介于通过阈值 "
                    f"{fmt_pct(p_t)} 与部分阈值 {fmt_pct(part_t)} 之间"
                )
            return "FAIL", f"主区域「{plabel}」差异率 {fmt_pct(pr)} > 部分阈值 {fmt_pct(part_t)}（全页 {fmt_pct(fr)}）"
        if fr <= part_t:
            return "PARTIAL", f"全页差异率 {fmt_pct(fr)} 介于通过阈值 {fmt_pct(p_t)} 与部分阈值 {fmt_pct(part_t)} 之间（含预期不支持区）"
        return "FAIL", f"差异率 {fmt_pct(fr)} > 部分阈值 {fmt_pct(part_t)}（预期不支持区外仍有较大差异）"

    # contrast: 仅作对照，不要求对齐
    if fr <= p_t:
        return "PASS", f"意外对齐：全页差异率 {fmt_pct(fr)} ≤ 通过阈值 {fmt_pct(p_t)}"
    if fr <= part_t:
        return "PARTIAL", f"对照例：全页差异率 {fmt_pct(fr)} ≤ 部分阈值 {fmt_pct(part_t)}（表单控件部分接近）"
    return "UNSUPPORTED", f"预期不支持（表单/IME 不在 M2）：全页差异率 {fmt_pct(fr)} > 部分阈值 {fmt_pct(part_t)}"


# --------------------------------------------------------------------------- #
# 新引擎渲染 + 对比
# --------------------------------------------------------------------------- #
def make_artifacts(out_dir: Path, name: str, golden_path: Path, new_path: Path, cmp: dict, thr: int) -> list:
    if cmp is None or cmp.get("size_mismatch") or cmp.get("full") is None:
        return []
    g = load_rgba(golden_path).convert("RGB")
    n = load_rgba(new_path).convert("RGB")
    full = cmp["full"]
    ga = np.asarray(g).astype(np.float32)
    overlay = np.clip(ga * 0.28, 0, 255).astype(np.uint8)
    overlay[full["mask"]] = (255, 64, 64)
    diff_im = Image.fromarray(overlay, "RGB")
    diff_path = out_dir / f"{name}.diff.png"
    diff_im.save(diff_path)

    w, h = g.size
    gap, header = 8, 18
    side = Image.new("RGB", (w * 3 + gap * 2, h + header), (18, 18, 20))
    d = ImageDraw.Draw(side)
    d.text((4, 3), f"{name}: C99 golden | new engine | diff > {thr}", fill=(230, 230, 230))
    side.paste(g, (0, header))
    side.paste(n, (w + gap, header))
    side.paste(diff_im, (2 * (w + gap), header))
    side_path = out_dir / f"{name}.side.png"
    side.save(side_path)
    return [diff_path, side_path]


def empty_row(case: Case) -> dict:
    return {
        "case": case, "status": "ERROR", "verdict": "", "error": None,
        "cmp": None, "full": None, "primary": None, "primary_label": "全页",
        "regions": [], "c99_cmd": "", "new_cmd": "", "app_root": "",
        "elapsed": None, "log": None, "artifacts": [],
    }


def run_compare(root: Path, cases: list[Case], args, golden_results: dict) -> tuple[int, list, list]:
    host = resolve_path(root, args.host)
    engine = resolve_path(root, args.engine)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    env = base_env()
    missing = []
    if not host.is_file():
        missing.append(("host", host, "host/build.sh（或导出 HN_HOST / --host 指定）"))
    if not engine.is_file():
        missing.append(("engine", engine, "cd engine && moon build --target wasm --release（或 HN_ENGINE / --engine）"))
    if missing:
        for what, p, hint in missing:
            print(f"[parity] 新引擎 {what} 不存在: {p}", file=sys.stderr)
            print(f"         修复: {hint}", file=sys.stderr)
        print("[parity] 已跳过新引擎对比；可先运行 --golden-only 生成/校验 golden。", file=sys.stderr)
        rows = []
        for c in cases:
            row = empty_row(c)
            row["status"] = "SKIP"
            row["verdict"] = "跳过：未找到新引擎 host/engine"
            row["error"] = "；".join(f"{w} 缺失: {p}" for w, p, _ in missing)
            rows.append(row)
        return 2, rows, [m[0] for m in missing]

    oracle = resolve_path(root, args.oracle)
    oracle_disp = rel(root, oracle)
    host_disp = rel(root, host)
    engine_disp = rel(root, engine)
    rows = []
    for c in cases:
        row = empty_row(c)
        golden = GOLDEN_DIR / f"{c.name}.png"
        out_png = OUT_DIR / f"{c.name}.png"
        log_path = OUT_DIR / f"{c.name}.log"
        out_png.unlink(missing_ok=True)
        if not golden.is_file():
            row["error"] = f"golden 缺失: {rel(root, golden)}（先运行 --golden-only）"
            row["verdict"] = "错误：golden 缺失"
            rows.append(row)
            print(f"[run] ERROR {c.name}: golden 缺失")
            continue

        app_root_abs, app_root_show = app_root_for(root, c, args.app_root)
        c99_cmd = (
            f"HN_CLOCK={ENV['HN_CLOCK']} HN_RENDER_SCALE={ENV['HN_RENDER_SCALE']} "
            f"{shlex.quote(oracle_disp)} render {shlex.quote(c.page)} "
            f"spikes/parity/out/raw/{c.name}.png {c.w} {c.h}"
        )
        new_cmd = (
            f"HN_CLOCK={ENV['HN_CLOCK']} {shlex.quote(host_disp)} --page {shlex.quote(c.page)} "
            f"--app-root {shlex.quote(app_root_show)} --wasm {shlex.quote(engine_disp)} "
            f"--out spikes/parity/out/{c.name}.png --width {c.w} --height {c.h} --timeout-ms {args.timeout_ms}"
        )
        row["c99_cmd"], row["new_cmd"], row["app_root"] = c99_cmd, new_cmd, app_root_show

        cmd = [
            str(host), "--page", c.page, "--app-root", str(app_root_abs),
            "--wasm", str(engine), "--out", str(out_png),
            "--width", str(c.w), "--height", str(c.h), "--timeout-ms", str(args.timeout_ms),
        ]
        t0 = time.time()
        timed_out = False
        try:
            proc = subprocess.run(
                cmd, cwd=str(root), env=env, capture_output=True, text=True,
                timeout=args.timeout_ms / 1000.0 + 20.0,
            )
            rc, stdout, stderr = proc.returncode, proc.stdout, proc.stderr
        except subprocess.TimeoutExpired as e:
            timed_out = True
            rc = -1
            stdout = e.stdout.decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
            stderr = e.stderr.decode("utf-8", "replace") if isinstance(e.stderr, bytes) else (e.stderr or "")
        elapsed = time.time() - t0
        row["elapsed"] = elapsed
        log_path.write_text(
            f"# cmd: {new_cmd}\n# rc={rc} elapsed={elapsed:.2f}s timeout={timed_out}\n"
            f"--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n",
            encoding="utf-8",
        )
        row["log"] = rel(root, log_path)

        if timed_out or rc != 0 or not out_png.is_file():
            tail = " | ".join((stderr or stdout or "").strip().splitlines()[-3:])
            reason = f"timeout>{args.timeout_ms}ms" if timed_out else f"rc={rc}"
            row["error"] = f"新引擎渲染失败（{reason}）: {tail or '无输出'}"
            row["verdict"] = "错误：新引擎渲染失败"
            rows.append(row)
            print(f"[run] ERROR {c.name}: {row['error']}")
            continue

        try:
            cmp = compare_images(golden, out_png, args.pixel_threshold, c)
        except Exception as e:  # noqa: BLE001
            row["error"] = f"对比失败: {e}"
            row["verdict"] = "错误：对比失败"
            rows.append(row)
            print(f"[run] ERROR {c.name}: {row['error']}")
            continue

        status, verdict = classify(c, cmp, args)
        row["status"] = status
        row["verdict"] = verdict
        row["cmp"] = cmp
        row["full"] = cmp.get("full")
        row["primary"] = cmp.get("primary")
        row["primary_label"] = cmp.get("primary_label", "全页")
        row["regions"] = cmp.get("regions", [])
        try:
            row["artifacts"] = [rel(root, p) for p in make_artifacts(OUT_DIR, c.name, golden, out_png, cmp, args.pixel_threshold)]
        except Exception as e:  # noqa: BLE001
            print(f"[run] WARN {c.name}: 生成 diff 可视化失败: {e}")
        rows.append(row)
        if cmp.get("size_mismatch"):
            print(f"[run] {status:11s} {c.name:12s} 尺寸不一致 golden {cmp['golden_size']} vs new {cmp['new_size']}")
        else:
            fr = cmp["full"]["diff_ratio"]
            pr = cmp["primary"]["diff_ratio"]
            extra = f" region[{row['primary_label']}]={fmt_pct(pr)}" if cmp["primary"] is not cmp["full"] else ""
            print(
                f"[run] {status:11s} {c.name:12s} full={fmt_pct(fr)} maxΔ={cmp['full']['max_diff']} "
                f"SSIM={cmp['full']['ssim']:.4f}{extra}  ({elapsed:.1f}s)"
            )

    rc = 0
    if any(r["status"] in ("ERROR", "SKIP") for r in rows):
        rc = 2
    return rc, rows, []


# --------------------------------------------------------------------------- #
# REPORT.md
# --------------------------------------------------------------------------- #
STATUS_ORDER = ["PASS", "PARTIAL", "FAIL", "UNSUPPORTED", "ERROR", "SKIP"]


def git_info(root: Path) -> tuple[str, int]:
    try:
        head = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=str(root), capture_output=True, text=True, timeout=5).stdout.strip()
        st = subprocess.run(["git", "status", "--porcelain"], cwd=str(root), capture_output=True, text=True, timeout=5).stdout
        return head or "?", len([ln for ln in st.splitlines() if ln.strip()])
    except Exception:  # noqa: BLE001
        return "?", 0


def file_meta(path: Path) -> str:
    if not path.is_file():
        return "缺失"
    return f"{path.stat().st_size // 1024} KB, sha256 {sha256_file(path)[:12]}…"


def build_report(root: Path, cases: list[Case], rows: list[dict], args, golden_results: dict, skip_reasons: list) -> str:
    now = datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
    head, dirty = git_info(root)
    prov = load_provenance(PROVENANCE)
    by_name = {r["case"].name: r for r in rows}
    host = resolve_path(root, args.host)
    engine = resolve_path(root, args.engine)
    oracle = resolve_path(root, args.oracle)
    golden_files = sorted(GOLDEN_DIR.glob("*.png"))
    golden_total = sum(p.stat().st_size for p in golden_files)
    counts = {s: 0 for s in STATUS_ORDER}
    for r in rows:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    core = [r for r in rows if r["case"].category == "core"]
    core_pass = sum(1 for r in core if r["status"] == "PASS")
    core_partial = sum(1 for r in core if r["status"] == "PARTIAL")

    L = []
    A = L.append
    A("# M2 C99 静态对等报告（spikes/parity）")
    A("")
    A("> 本文件由 `spikes/parity/run_parity.sh` 自动生成；重跑会覆盖。基线快照见 [`baseline-m1.md`](baseline-m1.md)。")
    A("")
    A(f"- 生成时间: {now}")
    A(f"- 分支/提交: `{head}`（工作树{'有 ' + str(dirty) + ' 项未提交改动' if dirty else '干净'}）")
    A(f"- 判定口径: 差异像素 = 任一 RGBA 通道差 > **{args.pixel_threshold}**；"
      f"**PASS** ≤ {fmt_pct(args.pass_threshold)}，**PARTIAL** ≤ {fmt_pct(args.partial_threshold)}，否则 **FAIL**")
    A(f"- 尺寸: 页面 `<meta name=\"hn-window\">` 或 manifest 显式表；`--app-root` 默认 `{args.app_root}`（manifest 可覆盖为 `.`）")
    A(f"- Oracle: `{rel(root, oracle)}`（{file_meta(oracle)}）")
    A(f"- 新引擎: `{rel(root, host)}`（{file_meta(host)}）+ `{rel(root, engine)}`（{file_meta(engine)}）")
    A(f"- Golden: `golden/` 共 {len(golden_files)} 张 / {golden_total / 1024:.0f} KB（C99 原尺寸；Pillow 无损重压，逐像素一致；"
      f"每例渲染两次校验可复现，raw sha256 见 `golden/provenance.tsv`）")
    A(f"- 固定环境: `HN_CLOCK={ENV['HN_CLOCK']}`、`HN_RENDER_SCALE={ENV['HN_RENDER_SCALE']}`（C99 关动画/1x；新引擎仍传入）")
    A("")

    if skip_reasons:
        A("## 对比未执行 / 部分跳过")
        A("")
        A(f"缺少新引擎依赖：{', '.join(skip_reasons)}。先构建 host/engine 后重跑 `spikes/parity/run_parity.sh`；"
          "或先用 `--golden-only` 只生成/校验 golden。")
        A("")
        missing = []
        if not host.is_file():
            missing.append(f"- host 缺失: `{host}` → 运行 `host/build.sh`（或 `--host` / `HN_HOST`）")
        if not engine.is_file():
            missing.append(f"- engine.wasm 缺失: `{engine}` → 运行 `cd engine && moon build --target wasm --release`（或 `--engine` / `HN_ENGINE`）")
        L.extend(missing)
        A("")

    A("## 摘要")
    A("")
    A(f"- 用例: **{len(rows)}**（core {len(core)} / partial {sum(1 for r in rows if r['case'].category == 'partial')} / "
      f"contrast {sum(1 for r in rows if r['case'].category == 'contrast')}）")
    A(f"- 状态: " + " · ".join(f"**{s}** {counts[s]}" for s in STATUS_ORDER if counts.get(s, 0) or s in ("PASS", "PARTIAL", "FAIL")))
    A(f"- core 通过: {core_pass}/{len(core)}（另有 PARTIAL {core_partial}）")
    A("")
    A("| 示例 | 类别 | 尺寸 | 状态 | 全页 >" + str(args.pixel_threshold) + " | 区域 >" + str(args.pixel_threshold) + " | 最大Δ | 平均Δ | SSIM(全页) | 差异 bbox |")
    A("|---|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        c = r["case"]
        full, primary = r["full"], r["primary"]
        is_region = primary is not None and full is not None and primary is not full
        reg_cell = f"{fmt_pct(primary['diff_ratio'])}（{r['primary_label']}）" if is_region else "—"
        if r["status"] in ("ERROR", "SKIP"):
            A(f"| {c.name} | {c.category} | {c.w}×{c.h} | {r['status']} | — | — | — | — | — | — |")
        elif full is None:
            A(f"| {c.name} | {c.category} | {c.w}×{c.h} | {r['status']} | — | — | — | — | — | — |")
        else:
            A(f"| {c.name} | {c.category} | {c.w}×{c.h} | {r['status']} | {fmt_pct(full['diff_ratio'])} | {reg_cell} | "
              f"{full['max_diff']} | {full['mean_abs_diff']:.2f} | {full['ssim']:.4f} | {fmt_bbox(full['bbox'])} |")
    A("")

    A("## 依赖与已知不支持项")
    A("")
    A("| 示例 | 类别 | 依赖标签 | 已知差异 / 不支持项 |")
    A("|---|---|---|---|")
    for c in cases:
        A(f"| {c.name} | {c.category} | {', '.join(c.deps) if c.deps else '—'} | {c.known_gaps or '—'} |")
    A("")
    A("依赖标签速查：`css:same-name` = C99 `hncore` 按同名 `.css` 自动装载（无需 `<link>`）；`css:link` = `<link rel=stylesheet>` 外链；"
      "`include` = `<include src>`；`png`/`gif`/`lottie` = 图片/动画资源；`form` = 表单控件；`hx-ignored` = 初始态不执行的 hx/sys 属性；"
      "`shadow`/`opacity`/`gradient`/`css-vars`/`inline-block`/`pre` = 涉及样式/布局面。")
    A("")

    A("## 逐例明细")
    A("")
    for r in rows:
        c = r["case"]
        A(f"### {c.name} — {r['status']}")
        A("")
        A(f"- 页面: [`{c.page}`](../../{c.page})（{c.w}×{c.h}，尺寸来源: {c.size_source}"
          + (f"；{c.size_note}" if c.size_note else "") + "）")
        A(f"- 类别: `{c.category}` · 依赖: {', '.join(c.deps) if c.deps else '—'}")
        A(f"- 特性: {c.features}")
        if c.known_gaps:
            A(f"- 已知差异/不支持: {c.known_gaps}")
        A(f"- 结论: **{r['status']}** — {r['verdict']}")
        if r["status"] in ("ERROR", "SKIP"):
            if r["error"]:
                A(f"- 错误: {r['error']}")
            if r["log"]:
                A(f"- 日志: `{r['log']}`")
            if r.get("c99_cmd"):
                A(f"- C99: `{r['c99_cmd']}`")
            if r.get("new_cmd"):
                A(f"- 新引擎: `{r['new_cmd']}`")
            A("")
            continue

        p = prov.get(c.name, {})
        A("- golden 复现: "
          + (f"raw `{p.get('raw_bytes', '?')}` B / sha `{p.get('raw_png_sha256', '?')[:12]}…`；"
             f"pixel sha `{p.get('pixel_sha256', '?')[:12]}…`；deterministic=`{p.get('deterministic', '?')}`"
             if p else "（无 provenance）"))
        A(f"- C99: `{r['c99_cmd']}`")
        A(f"- 新引擎: `{r['new_cmd']}`")
        if r["cmp"] and r["cmp"].get("size_mismatch"):
            A(f"- 尺寸: golden {r['cmp']['golden_size'][0]}×{r['cmp']['golden_size'][1]} vs new {r['cmp']['new_size'][0]}×{r['cmp']['new_size'][1]}（不一致，未做逐像素 diff）")
        elif r["full"] is not None:
            f = r["full"]
            A(f"- 全页 diff: 差异像素 **{f['diff_pixels']}** / {f['pixels']} = **{fmt_pct(f['diff_ratio'])}**；"
              f"最大Δ {f['max_diff']}；平均Δ {f['mean_abs_diff']:.2f}；SSIM {f['ssim']:.4f}；bbox {fmt_bbox(f['bbox'])}")
            for reg in r["regions"]:
                rm = reg["metrics"]
                A(f"- 区域「{reg['label']}」`{reg['region'][0]},{reg['region'][1]},{reg['region'][2]},{reg['region'][3]}` diff: "
                  f"差异像素 **{rm['diff_pixels']}** / {rm['pixels']} = **{fmt_pct(rm['diff_ratio'])}**；"
                  f"最大Δ {rm['max_diff']}；平均Δ {rm['mean_abs_diff']:.2f}；SSIM {rm['ssim']:.4f}；bbox {fmt_bbox(rm['bbox'])}")
        if r["artifacts"]:
            A("- 产物: " + " · ".join(f"[`{a}`](../../{a})" for a in r["artifacts"] + [f"spikes/parity/out/{c.name}.png"]))
        if r["log"]:
            A(f"- 日志: [`{r['log']}`](../../{r['log']})（新引擎耗时 {r['elapsed']:.2f}s）")
        A("")

    A("## 复现")
    A("")
    A("```bash")
    A("# 1) 只用 C99 生成/校验 golden（每例跑两次验证可复现；写入 golden/、provenance.tsv、SHA256SUMS）")
    A("spikes/parity/run_parity.sh --golden-only")
    A("")
    A("# 2) 默认：golden + 新引擎渲染 + diff + 本报告")
    A("spikes/parity/run_parity.sh")
    A("")
    A("# 3) 复用现有 golden，只重跑新引擎与报告（M2 迭代常用）")
    A("spikes/parity/run_parity.sh --compare-only")
    A("")
    A("# 4) 子集 / 自定义阈值 / 可配置路径")
    A("spikes/parity/run_parity.sh --only inline-flow,agent-card")
    A("spikes/parity/run_parity.sh --pass-threshold 0.01 --partial-threshold 0.10 --pixel-threshold 8")
    A("spikes/parity/run_parity.sh --host host/build/hn-host --engine engine/_build/wasm/release/build/cmd/engine/engine.wasm")
    A("```")
    A("")
    A("说明：`out/` 为新引擎渲染、diff 可视化（`<name>.diff.png` 红=差异；`<name>.side.png` 左 C99/中新引擎/右 diff）、"
      "日志与 C99 raw 输出，已 gitignore；`golden/` 保留。C99 golden 原始 PNG 体积较大（约 0.5–3.2 MB/张），"
      "仓库中存的是 Pillow 无损重压版（逐像素一致，总计约 0.7 MB）；`--golden-only` 会重新校验。")
    A("")
    return "\n".join(L) + "\n"


# --------------------------------------------------------------------------- #
# CLI
# --------------------------------------------------------------------------- #
def parse_ratio(v: str) -> float:
    s = v.strip()
    try:
        return float(s[:-1]) / 100.0 if s.endswith("%") else float(s)
    except ValueError:
        raise argparse.ArgumentTypeError(f"非法阈值 {v!r}（示例: 0.02 或 2%）")


def parse_args(argv):
    ap = argparse.ArgumentParser(
        prog="run_parity.sh",
        description="M2 C99 静态对等基准：golden 生成、新引擎渲染、像素 diff 与 REPORT.md。",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "示例:\n"
            "  spikes/parity/run_parity.sh --golden-only          # 只生成/校验 C99 golden\n"
            "  spikes/parity/run_parity.sh                        # golden + 新引擎 + diff + 报告\n"
            "  spikes/parity/run_parity.sh --compare-only         # 复用 golden，只跑新引擎/报告\n"
            "  spikes/parity/run_parity.sh --only agent-card      # 子集\n"
            "  spikes/parity/run_parity.sh --list                 # 列出 manifest 用例\n"
        ),
    )
    ap.add_argument("--golden-only", action="store_true", help="只生成/校验 C99 golden（不跑新引擎）")
    ap.add_argument("--compare-only", action="store_true", help="复用已有 golden，只跑新引擎+对比+报告")
    ap.add_argument("--only", metavar="NAMES", help="逗号分隔的示例名子集")
    ap.add_argument("--list", action="store_true", help="列出 manifest 中的示例后退出")
    ap.add_argument("--host", default=os.environ.get("HN_HOST", "host/build/hn-host"), help="新引擎 host（默认 host/build/hn-host）")
    ap.add_argument("--engine", default=os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm"), help="新引擎 wasm（默认 engine/_build/.../engine.wasm）")
    ap.add_argument("--oracle", default=os.environ.get("HN_ORACLE", "dist/hncore-macos-arm64"), help="C99 oracle（默认 dist/hncore-macos-arm64）")
    ap.add_argument("--app-root", default="examples", help="新引擎 --app-root 默认值（manifest app_root=. 的示例仍用仓库根）")
    ap.add_argument("--pixel-threshold", type=int, default=8, help="差异像素判定：通道差 > N（默认 8）")
    ap.add_argument("--pass-threshold", type=parse_ratio, default=0.02, help="PASS 差异率上限（默认 0.02 = 2%%）")
    ap.add_argument("--partial-threshold", type=parse_ratio, default=0.15, help="PARTIAL 差异率上限（默认 0.15 = 15%%）")
    ap.add_argument("--timeout-ms", type=int, default=15000, help="新引擎渲染超时（默认 15000）")
    args = ap.parse_args(argv)
    if args.golden_only and args.compare_only:
        ap.error("--golden-only 与 --compare-only 不能同时使用")
    if args.pass_threshold < 0 or args.partial_threshold < 0 or args.pass_threshold > args.partial_threshold:
        ap.error("阈值需满足 0 ≤ pass-threshold ≤ partial-threshold")
    if args.partial_threshold > 1:
        ap.error("partial-threshold 应 ≤ 1")
    if args.pixel_threshold < 0 or args.pixel_threshold > 255:
        ap.error("pixel-threshold 应在 0..255")
    return args


def main(argv=None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    root = Path(os.environ.get("HN_PARITY_ROOT", DEFAULT_ROOT)).resolve()
    if not (root / "examples").is_dir():
        print(f"[parity] 错误: 仓库根似乎不对: {root}（缺 examples/）", file=sys.stderr)
        return 1

    cases = load_manifest(root, args.only)

    if args.list:
        print(f"{'name':14s} {'category':9s} {'size':10s} {'app_root':8s} {'region':16s} page")
        for c in cases:
            reg = f"{c.region[0]},{c.region[1]},{c.region[2]},{c.region[3]}" if c.region else "-"
            print(f"{c.name:14s} {c.category:9s} {str(c.w) + 'x' + str(c.h):10s} {c.app_root:8s} {reg:16s} {c.page}")
        return 0

    golden_results = {}
    golden_ok = True
    if not args.compare_only:
        golden_ok, golden_results = generate_goldens(root, cases, args)
        if not golden_ok and args.golden_only:
            return 1

    if args.golden_only:
        return 0 if golden_ok else 1

    rc, rows, skip_reasons = run_compare(root, cases, args, golden_results)
    missing_golden = any(r["status"] == "ERROR" and "golden 缺失" in (r["error"] or "") for r in rows)
    if missing_golden:
        # golden 缺失/生成失败（例如 oracle 报错）→ 报告仍写出，退出 1
        rc = 1
    report = build_report(root, cases, rows, args, golden_results, skip_reasons)
    REPORT.write_text(report, encoding="utf-8")
    print(f"[parity] 报告: {rel(root, REPORT)}")
    counts = {}
    for r in rows:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    print("[parity] " + " · ".join(f"{k}={counts[k]}" for k in STATUS_ORDER if k in counts))
    if not golden_ok:
        rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main())
