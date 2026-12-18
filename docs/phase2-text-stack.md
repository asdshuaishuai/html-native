# M4 纯 wasm 文本栈：第一步（字体度量解析）

> 目标：纯 wasm TTF/OTF 解析 + 整形 + 光栅 + 图集 + fallback，最终替换宿主 `hn:os/text`（CoreText）。本文件记录已落地的第一切片与后续。

## 已实现（`engine/font`，纯 MoonBit）
- `Font::parse(bytes) -> Font?`：sfnt 表目录（`0x00010000`/`true`/`OTTO`）；`.ttc` 取第一个 face；解析 `head`/`hhea`/`maxp`/`hmtx`/`cmap`。
- `cmap`：format 12（分组二分，platform 3 enc 10 / 0）、format 4（分段查找 + idDelta/idRangeOffset）、format 0（byte 表）。
- 度量：`units_per_em`、`ascent`/`descent`/`line_gap`（字体单位）、`glyph_id(cp)`、`advance(cp)`（hmtx；超 `num_hmetrics` 用最后一个 advance）、`ascent_px`/`descent_px`、`measure(text, size_px)`（缺失字形按 0.55*size 回退）。
- 测试（`engine/font/font_wbtest.mbt`，native）：读取 `/System/Library/Fonts/Supplemental/Arial.ttf`（缺失则跳过）：`units_per_em=2048`、`'A'` advance=1366、`Hello@16px` 宽度范围、CJK 缺失回退、垃圾/截断字节拒绝；2/2 通过。
- **glyf 简单字形 + 光栅**（`engine/font/glyph.mbt`）：`Font::glyph_points(cp)` 解析 TrueType 简单轮廓（flags 重复/短坐标/同值、x/y delta、endPts 分段）；`Font::raster_glyph(cp, size_px)` 轮廓缩放、4×4 超采样非零环绕填充、输出 `RasterGlyph{width,height,bearing_x,bearing_y,advance,alpha}`（alpha 0..255）。测试：Arial `'A'@32px` 位图非空/尺寸/bearing/墨量；空格返回 None；测试 3/3。
  - **精确二次贝塞尔 + 复合字形**：`flatten_contour` 按 on/off 点规则做 8 段二次曲线线性化（off→off 取中点）；`glyph_points_gid` 递归解析复合字形（ARG_1_AND_2_ARE_WORDS、XY 偏移、单 scale / xy scale / 2x2 变换；点对齐不支持）；测试 Arial `É (U+00C9)`（A + acute 复合）轮廓 ≥2 且光栅有墨。
  - 限制：CFF/OTF 无 glyf；复合点对齐不支持；无 hinting/抗锯齿精度仅 4×4；无字形图集/缓存。
- 未接入布局/绘制：引擎仍走宿主 `hn:os/text`（CoreText）；本包是 M4 纯 wasm 文本栈的可测试起点。

## 后续（未完成）
- CFF 轮廓/复合点对齐；字形图集/缓存；`GPOS`/kerning/连字/双向；多字体 fallback 与 TTC face 选择；从 `hn:os/app.asset` 加载字体字节；在 wasm 内替换 host text（默认切换 + 对等门禁）。
- 与宿主 CoreText 的像素/度量差异需单独报告（C99 单 face 整数 advance 口径差异已存在，见 `docs/phase1-text-layout.md` §5）。

## 验证
```
cd engine && moon test --target native ./font   # 3/3
```
