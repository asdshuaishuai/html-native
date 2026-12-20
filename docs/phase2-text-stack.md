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
- **默认 wasm 文本（已切换）**：`assets/fonts/NotoSansSC-{Regular,Bold}.ttf`（Noto Sans SC 子集：GB2312 常用字 + ASCII/标点；SIL OFL，`assets/fonts/OFL.txt`；各 ~2.35MB）；host `@default-400`/`@default-700` 解析；未声明 `hn-text` 且无 `hn-font` 时自动加载内置 Regular+Bold（按字重选择）；`hn-text=host` 强制宿主（CoreText/Stub）。**字形光栅改为扫描线 span 积分（2 子行 + 水平精确覆盖）**：default 页面 paint 42→5ms，inline-flow（默认 wasm）paint 15ms / 总 20ms（style 1/layout 4/paint 15）；bench 默认 wasm 稳态 12.0ms、冷启动 250ms（字形光栅已非瓶颈，仍受布局/字体加载限制）。`demos/font-wasm/gate.py` **30/30**（auto/wasm/default/auto_default/host + rare 缺字回退）。**缺字回退**：内置 Noto 子集未覆盖的字形（如 `龘`）按字符回退宿主 CoreText 度量/光栅（同 run 内混排）；`demos/font-wasm/rare.html` 验证。
- **开关与门禁**：`<meta name="hn-text" content="wasm|host">`：`wasm` 用 `hn-font` 或内置默认字体（缺则日志并回退 host）；`host` 忽略 `hn-font` 走宿主；未声明时有 `hn-font` 即 wasm，否则 host。`demos/font-wasm/gate.py` 门禁（11/11）：auto/wasm 加载字体、host 不加载；三者文本墨迹存在；wasm vs host 渲染不同（预期栅格/度量差异）；auto == wasm。默认仍是宿主（未带 hn-font 的页面不变）。
- **已接入引擎（opt-in）**：`<meta name="hn-font" content="Arial.ttf">` → `main` 经 `load_asset` 读字体字节并 `@font.Font::parse` → `shaper.mbt` 的 `wasm_font` 路径：`measure_text_styled` 用字体度量；`draw_text_run` 用 `raster_glyph`（字形缓存 `cp|size`）+ alpha 合成，**不调用宿主 `hn:os/text`**；无 `hn-font` 时默认仍走 CoreText。demo：`demos/font-wasm/demo.html`（app-root `/System/Library/Fonts/Supplemental`，Arial），截图文本正立可读（Hello, Arial — Éé 123 + 两行）；`demos/font-wasm/run_e2e.sh` 校验日志 `text: wasm font loaded: Arial.ttf` + PNG 非空。
  - **CJK**：`demos/font-wasm/cjk.html` 用 `Arial Unicode.ttf`（22MB，app-root `/System/Library/Fonts/Supplemental`）渲染「你好，Arial Unicode — 中文 123」+ 中文说明；`demos/font-wasm/run_e2e.sh` 同时校验 Latin（Arial）与 CJK（Arial Unicode）两例（截图 `screenshots/cjk.png`）；RSS ~127MB（字体 22MB 在 wasm 内存中）。
  - **kerning（kern format 0 + GPOS PairPos）**：`Font::parse` 解析 TrueType `kern` 表（format 0 pair）与 GPOS `kern` feature（PairPos format 1 显式对 + format 2 class 矩阵；`gpos_c1/gpos_c2/gpos_mat`；kern 表优先，GPOS 补齐）；`Font::kern/kern_cp` 提供字形对偏移；`measure` 与引擎 wasm 绘制（同字体相邻字符）累加 kerning（px 取整）；测试 Arial `AV`、Noto `AV`（-18，format 2）与 `/`+`ì`（12，format 1）；`engine/font` 5/5。
  - **fallback 链**：`hn-font="Arial.ttf, Arial Unicode.ttf"`（`demos/font-wasm/fallback.html`）逐字符选第一个有 advance 的字体：Latin 用 Arial、CJK 用 Arial Unicode；度量/绘制/字形缓存 key 含字体索引；截图 `screenshots/fallback.png`（Hello 世界 — Éé 123）；`run_e2e.sh` 校验三例。
  - 限制：单字体无 fallback（Arial 无 CJK 时缺字形按 0.55×size 前进留空；CJK 需换 Arial Unicode 字体）；无 kerning/整形/hinting；仅 TTF glyf（CFF/OTF 未支持）；每帧按 run 逐字形查缓存/光栅（首帧慢）；字体字节从 app.asset 读取（demo 依赖 macOS 系统 Arial 路径，字体不入库）。

## 后续（未完成）
- **CFF/OTF（非 CID）已支持**：`engine/font/cff.mbt` 解析 CFF INDEX/DICT/CharStrings/Private Subrs/Global Subrs，Type2 charstring 常用操作（rmoveto/hmoveto/vmoveto/rlineto/hlineto/vlineto/rrcurveto/rcurveline/rlinecurve/vvcurveto/hhcurveto/vhcurveto/hvcurveto、callsubr/callgsubr、hintmask/cntrmask、flex/hflex/hflex1/flex1、endchar），三次曲线 8 段展平；glyf 优先、glyf 缺失时用 CFF；STIXGeneral.otf 渲染（`demos/font-wasm/stix.html`，截图 `screenshots/stix.png`；font 6/6；gate 27/27）。
- 复合字形点对齐（`ARGS_ARE_XY_VALUES=0`：父复合点 arg1 对齐到组件变换后点 arg2）已支持（`point_at`）；CFF CID 仍未支持；字形图集（跨帧每字形缓存已做，wasm/host 缓存上限 8192 条）。`GPOS`/kerning/连字/双向；多字体 fallback 与 TTC face 选择；从 `hn:os/app.asset` 加载字体字节；在 wasm 内替换 host text（默认切换 + 对等门禁）。
- 与宿主 CoreText 的像素/度量差异需单独报告（C99 单 face 整数 advance 口径差异已存在，见 `docs/phase1-text-layout.md` §5）；当前 wasm 路径是 opt-in，不用于对等报告。
- 复合点对齐、CFF/OTF、kerning/GPOS、fallback、BiDi、hinting、多 face TTC 选择。

## 验证
```
cd engine && moon test --target native ./font   # 3/3
```
