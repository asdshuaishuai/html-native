# M4 纯 wasm 文本路径 demo（opt-in）

`demo.html`：`<meta name="hn-font" content="Arial.ttf">` → 引擎经 `hn:os/app.asset` 读取字体字节（`--app-root /System/Library/Fonts/Supplemental`），`engine/font` 解析 TTF（head/hhea/maxp/hmtx/cmap/glyf/loca）→ 度量（`measure`/ascent/descent）→ glyf 轮廓（含复合字形 É）→ 4×4 超采样 alpha 光栅 → 引擎按字形缓存绘制；**不调用宿主 `hn:os/text`**。

```
./host/build/hn-host --page demos/font-wasm/demo.html \
  --app-root /System/Library/Fonts/Supplemental \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/font-wasm/screenshots/demo.png --width 620 --height 220
```
日志：`text: wasm font loaded: Arial.ttf (773236 bytes)`；截图 `screenshots/demo.png` 文本正立可读（Hello, Arial — Éé 123 / 两行说明）。
`cjk.html`：`hn-font="Arial Unicode.ttf"`（22MB）渲染中文「你好，Arial Unicode — 中文 123」；`run_e2e.sh` 同时验证 Latin 与 CJK（截图 `screenshots/cjk.png`）。`fallback.html`：`hn-font="Arial.ttf, Arial Unicode.ttf"` 逐字符 fallback（Latin Arial + CJK Arial Unicode）；`default.html`：`hn-text=wasm` 无 `hn-font` → 内置 `assets/fonts/NotoSansSC-{Regular,Bold}.ttf`（OFL 子集；host `@default-400/700`）；默认（无 `hn-font`/无 `hn-text`）同样走内置默认字体；`hn-text=host` 强制宿主；`run_e2e.sh` 校验四例（含 default）；`stix-lig.html`：STIX GSUB `liga` 连字（fi/fl/ffi；`screenshots/stix-lig.png`）。`cid.html`：`hn-font="NotoSansCJKsc-sub.otf"`（CFF CID，Noto Sans CJK SC 子集，FDArray/FDSelect）→ 纯 wasm 中文渲染（`screenshots/cid.png`；run_e2e 6 例；gate 30/30）。`stix.html`：`hn-font="STIXGeneral.otf"`（CFF/OTF Type2）→ 纯 wasm 轮廓渲染（`screenshots/stix.png`；run_e2e 5 例；gate 27/27）。`rare.html`：内置 Noto 子集缺字（`龘`）回退宿主单字符（gate 23/23）。`gate.py` 校验 `hn-text=wasm|host` 与默认 wasm（auto_default == default builtin；**30/30**）：auto/wasm 加载字体、host 不加载、墨迹存在、wasm≠host、auto==wasm。`run_e2e.sh` 校验三例（截图 `screenshots/fallback.png`）。注意：demo 依赖 macOS 系统字体路径（字体不入库）；缺字体/解析失败时日志报错并回退宿主文本。仅 Latin/ASCII（Arial 无 CJK；缺失字形按 0.55×size 前进并留空）；无 kerning/整形；仅 TTF glyf（CFF/OTF 未支持）。
