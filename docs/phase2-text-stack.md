# M4 纯 wasm 文本栈：第一步（字体度量解析）

> 目标：纯 wasm TTF/OTF 解析 + 整形 + 光栅 + 图集 + fallback，最终替换宿主 `hn:os/text`（CoreText）。本文件记录已落地的第一切片与后续。

## 已实现（`engine/font`，纯 MoonBit）
- `Font::parse(bytes) -> Font?`：sfnt 表目录（`0x00010000`/`true`/`OTTO`）；`.ttc` 取第一个 face；解析 `head`/`hhea`/`maxp`/`hmtx`/`cmap`。
- `cmap`：format 12（分组二分，platform 3 enc 10 / 0）、format 4（分段查找 + idDelta/idRangeOffset）、format 0（byte 表）。
- 度量：`units_per_em`、`ascent`/`descent`/`line_gap`（字体单位）、`glyph_id(cp)`、`advance(cp)`（hmtx；超 `num_hmetrics` 用最后一个 advance）、`ascent_px`/`descent_px`、`measure(text, size_px)`（缺失字形按 0.55*size 回退）。
- 测试（`engine/font/font_wbtest.mbt`，native）：读取 `/System/Library/Fonts/Supplemental/Arial.ttf`（缺失则跳过）：`units_per_em=2048`、`'A'` advance=1366、`Hello@16px` 宽度范围、CJK 缺失回退、垃圾/截断字节拒绝；2/2 通过。
- 未接入布局/绘制：引擎仍走宿主 `hn:os/text`（CoreText）；本包是 M4 纯 wasm 文本栈的可测试起点。

## 后续（未完成）
- `glyf`/`loca`（简单/复合轮廓）或 CFF 轮廓解析；扫描线/超采样光栅；8-bit alpha 字形位图；字形图集/缓存；`GPOS`/kerning/连字/双向；多字体 fallback 与 TTC face 选择；从 `hn:os/app.asset` 加载字体字节；在 wasm 内替换 host text（默认切换 + 对等门禁）。
- 与宿主 CoreText 的像素/度量差异需单独报告（C99 单 face 整数 advance 口径差异已存在，见 `docs/phase1-text-layout.md` §5）。

## 验证
```
cd engine && moon test --target native ./font   # 2/2
```
