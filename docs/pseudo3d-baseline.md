# 伪 3D 组件基线：CSS 3D + wasm 软光栅

> 日期：2026-12-17 · 分支：`feat/moonbit-wasm-engine` · 对应 v0.5 §5/§8 与用户本轮"基于 CSS + wasm 构建一套基准的高性能伪 3D 组件（基本 3D 图像效果与网格）"。
> 演示：`demos/pseudo3d/showcase.html` → `demos/pseudo3d/screenshots/showcase.png`；基准：`demos/pseudo3d/bench.html` → `bench.png`。
> 诚实的性能口径：**全页 1280×880 组合场景 31 fps（32.2 ms/帧）未达 60 fps**；组件级 640×360 cube 109 fps / mesh 50 fps / CSS 层 86–160 fps；详见 §4。

## 1. 交付的组件基线

| 组件 | 声明方式（HTML/CSS 超集） | wasm 渲染 | 图像效果 |
|---|---|---|---|
| **CSS 3D 倾斜卡**（左/右） | `.tilt-stage { perspective: 1000px; display:flex; ... }` + `.tilt-card { transform-style: preserve-3d; transform: rotateY(-20deg) rotateX(7deg) translateZ(24px); }` + 卡面 `<img src="assets/card.ppm">` + 光泽/徽标/阴影层 | `@scene.render_tilt_card`（CSS 旋转/透视 → 3D 卡片：透视投影、圆角/边框/高光、柔和阴影、2 层叠层） | 真实图片贴图 + 透视 + 叠层景深 + 斜向高光 |
| **图像网格** `<hn-mesh>` | `<hn-mesh src="assets/mesh.ppm" cols="40" rows="26" effect="wave" amplitude="20" phase="0.8" width="538" height="258">` | `@scene.render_image_mesh`（细分网格 → 波浪/鞍形位移 + 解析法线 + Lambert/Blinn-Phong + 双线性纹理 + 透视校正 UV） | 图片按网格起伏/扭曲，受光变化；可 `wireframe` 叠网格 |
| **3D 场景/立方体** `<hn-scene>` | `<hn-scene width="538" height="258" background="#0b1024" camera="perspective 42deg"><hn-mesh geo="box" src="assets/cube.ppm" scale="0.92" rotate="0 28 0"/><hn-light type="directional" .../><hn-light type="ambient" .../></hn-scene>` | `@scene.render_cube`（6 面贴图、光照、背面剔除、透视、地面柔影） | 6 面真实贴图的立方体 + 光照 + 深度遮挡 |
| 2D 基础（承载组件） | CSS：`linear-gradient`、`border-radius`、`opacity`、flex 布局、`img`、位图文本 | `@render.Canvas` 2D + 手写 `paint.mbt` | 页面背景/面板/标签/阴影层 |
| 独立样张 | `spikes/3d/samples/*.png` | `spikes/3d` samples | tilt卡 / 64×44 图片网格 / 网格线框 / cube / Scene（球+柱+盒+地面） |

**CSS 3D 的当前边界（如实）**：引擎识别"有 `perspective` 的容器 + 子元素 `.tilt-card` + 子 `<img>`"→ 读取子元素 CSS `transform` 的 `rotateX/rotateY/rotateZ/translateZ` 与容器 `perspective`，交给 wasm `render_tilt_card` 渲染；**不是**任意 DOM 元素的通用 3D 逐层合成（后者 Phase 3，`@scene.css3d` 已提供矩阵/投影/命中辅助但未接入 paint）。`translateZ` 的层叠由渲染器内置 layers/shine 表达；页面里的 `.card-gloss/.card-tag/.card-badge/.card-shadow` 当前作为声明保留（由渲染器内部等效呈现），不逐层投影。

**`<hn-mesh>` / `<hn-scene>` 映射**（引擎 `engine/cmd/engine/paint.mbt`）：
- `<hn-mesh>`：`src`→image（PPM 解码）、`cols/rows`→grid、`amplitude`(px)→归一化 wave_amp、`phase`→wave_phase、`effect="twist"`→twist、`rotate="x y z"`→旋转、`wireframe`、`unlit`；视口=布局盒。
- `<hn-scene>`：`background`/CSS 背景色、`width/height`；子 `<hn-mesh geo="box" src rotate>` 提供立方体贴图与旋转；`<hn-light type="ambient|directional" intensity>` 解析（当前以 studio 光照参数渲染，强度/方向未逐项映射，记已知缺口）；用 `render_cube` 渲染。
- 同一份图片 `cube.ppm` 铺 6 面；后续可接 6 面独立贴图/OBJ（`Mesh::from_obj` 已在 scene 包实现）。

## 2. CSS/HTML 超集语法实际用到（parser-core 引擎）
- HTML：`<!DOCTYPE>`/`meta`/`style`/`div`/`img`/`hn-mesh`/`hn-scene`/`hn-light`；`hn-window/hn-title/hn-theme/hn-bench` manifest。
- CSS：`.class`/复合/后代/群组选择器；`display:flex`、`flex-direction`、`justify-content: space-between/center`、`align-items`、`gap`、`width/height`、`padding/margin`、`position:absolute/relative`、`left/top/right/bottom`、`overflow:hidden`、`border-radius`、`background` 颜色/`linear-gradient(...)`（多 stop 取首尾）、`color`、`font-size`、`opacity`、`perspective`、`transform`、`transform-style`、`object-fit`。
- 文本：DOM 文本用 8×12 ASCII 位图字体（`bitmap_font.mbt`，scale 由 font-size 推导）；中文/大标题由图片资产承担（卡面、网格图、立方体贴图均由 `demos/pseudo3d/tools/gen_assets.py` 生成，可复现）。

## 3. 渲染管线（wasm 内）
```
HTML+CSS → DOM/CSSOM/级联/布局（@dom/@html/@css/@style/@layout）
  → paint.mbt（DOM+computed style+box → Canvas）
      ├─ 2D：背景色/圆角/渐变/位图文本/图片（PPM）
      ├─ CSS 3D→render_tilt_card（透视/旋转/高光/柔影/叠层）
      ├─ <hn-mesh>→render_image_mesh（网格位移+法线光照+双线性纹理+z-buffer）
      └─ <hn-scene>→render_cube（6 面+光照+背面剔除+柔影）
  → RGBA8 帧（非预乘）→ hn:os/frame.present → host PNG /（后续窗口）
```
渲染器细节（`engine/RENDER.md`）：`Rasterizer` 平面方程增量光栅 + z-buffer + 透视校正 UV/法线/世界坐标 + Lambert/Blinn-Phong + alpha 混合 + 背面剔除 + 线框；`Canvas` 2D 与 `Image`/PPM；`Mesh` 内置 plane/box/sphere/cylinder/grid + OBJ 最小子集；`Scene` 层级/相机/光照；`css3d.mbt` 矩阵/投影/命中。

## 4. 性能基准

### 4.1 组件 raw 基准（render-3d；Apple M4 10 核/24 GB，macOS arm64，wasmtime 48.0.2，release，warmup 2 + 24 帧）
| 用例（每帧） | wasm ms | wasm FPS | native ms |
|---|---:|---:|---:|
| tilt_card 800×600（缓存卡面，3 层） | 30.4 | 32.9 | 11.3 |
| tilt_card 800×600（每帧重建卡面） | 50.4 | 19.9 | 18.3 |
| image_mesh 640×360 32×24 lit+bilinear | 19.8 | 50.6 | 10.1 |
| image_mesh 800×600 32×24 / 64×48 / 96×72 | 39.7 / 42.3 / 46.3 | 25.2 / 23.6 / 21.6 | 19.3 / 19.6 / 23.8 |
| image_mesh 800×600 64×48 unlit | 25.4 | 39.3 | 10.1 |
| cube 640×360 / 800×600 / 1280×720 | 9.1 / 24.3 / 37.8 | 109 / 41 / 26.5 | 3.6 / 10.0 / 14.6 |
| scene 640×360 / 800×600 / 1280×720（3,077 tris） | 26.1 / 59.8 / 96.6 | 38 / 17 / 10 | 11.7 / 26.4 / 42.4 |
| css_layer 800×600 rotateY 24° / 64° | 11.7 / 6.3 | 86 / 160 | 4.8 / 2.6 |

要点：**填充率 × 光照/纹理是瓶颈，不是三角形数**（32×24→96×72 仅 +17%；受光比无光 +67%；nearest 比 bilinear -17%；线框 +9%）；native 比 wasm 快约 2.0–2.8×；render-3d 已做平面方程增量光栅、高光整数快速幂、卡片正/背层顺序、8.8 定点双线性、SDF 免 sqrt 等优化（wasm 整体 2.0–3.1×）。

### 4.2 整页集成基准（本引擎 + host；1280×880；`bench.html`，`hn-bench=120`，119 帧稳态，无渲染缩放）
| 指标 | 数值 |
|---|---:|
| 稳态 paint/帧（1 CSS 3D 卡 + 40×26 网格 + cube + 2D 页框/文本） | **32.2 ms（≈31 fps）** |
| 首帧 paint（含 3 份 PPM 解码 ~2.5 MB + 纹理构建） | 62 ms |
| showcase 首帧 paint（2 卡 + mesh + cube + 2D） | 91 ms（含资产解码）；host 总 202 ms（compile 47.5 ms、PNG 56.8 ms） |
| 背景/文本（缓存渐变后） | ~7 ms（缓存前 13.6 ms） |
| 组件分项（352×246，无背景缓存时） | 卡 ≈11 ms、网格 ≈9 ms、cube ≈4.7 ms |
| 引擎 wasm | 374,613 B（全包 + 位图字体） |
| host | 22.6 MB（static `libwasmtime.a`）；RSS ≈ 67 MB |

**结论**：这是一套**可展示、可复现、可优化**的伪 3D 基线，不是"已达成全页 60fps"的成品。优化优先级（按收益/成本）：
1. **渲染分辨率缩放**：当前 `hn-render-scale` 能力已留，但离屏新建 Canvas + 双线性上采样反而更慢（42.7 vs 38.8 ms）；需**复用离屏画布** + 更快上采样（SIMD/线性），预期 0.5–0.67 缩放下组件成本 ~2–3× 下降。
2. **阴影/高光成本**：tilt 卡柔影是主要成本之一；可调 `shadow_blur/alpha`、或缓存整张静态卡（只对动画重绘）。
3. **SIMD v128**：受光网格/渐变/双线性采样可向量化（MoonBit `core/v128` 实验可用；wasm 标量兜底）。
4. **GPU 命令缓冲**（`hn:os/gpu`）把光栅交给 Metal；wasm 只做几何/光照/命令提交（Phase 2）。
5. **整页静态层缓存**：背景（已缓存）+ 静态卡片缓存；动画层独立重绘。
6. **降低网格/层数**：视觉可接受的前提下 32×20 网格、单层卡；或 640×360 目标场景。

## 5. 复现
```bash
# 资产（可复现）
python3 demos/pseudo3d/tools/gen_assets.py        # card/mesh/cube PPM+PNG
python3 demos/pseudo3d/tools/gen_font.py          # 8x12 ASCII 位图字体表
# 构建 + 渲染
cd engine && moon build --target wasm --release && cd ..
host/build.sh
./host/build/hn-host --page demos/pseudo3d/showcase.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/pseudo3d/screenshots/showcase.png --width 1280 --height 880
./host/build/hn-host --page demos/pseudo3d/bench.html \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/pseudo3d/screenshots/bench.png --width 1280 --height 880
# 独立组件样张/基准
bash spikes/3d/run_samples.sh && bash spikes/3d/run_bench.sh all
```
样张：`demos/pseudo3d/screenshots/showcase.png`、`bench.png`；独立组件：`spikes/3d/samples/{tilt_card,image_mesh,image_mesh_wire,cube,scene_showcase}.png`。

## 6. 与 v0.5 / 用户目标的对应
- "验证 wasm+wasi 作为引擎基座、MoonBit 作为引擎构建语言"→ `docs/phase0-feasibility.md`（go）。
- "构建 HTML+CSS 超集语法解析引擎"→ `engine/dom|html|css|style`（自研，33 测试，`engine/PARSER.md`）；本页由它解析/级联。
- "基于 CSS + wasm 构建基准高性能伪 3D 组件（3D 图像效果与网格）"→ 本文 + `demos/pseudo3d/` + `engine/render|scene`；已实现 CSS 3D 卡、图片网格、立方体/场景、独立样张与 raw/integration 基准；性能未达全页 60fps，优化路线明确。
- 核心仍 no-webview：渲染全在 wasm 软光栅内完成，宿主仅 Wasmtime + 帧传输/PNG。


## 7. M1 交互升级（2026-12-18）

- **真窗/输入**：`hn:os` v0.2（`window.*`/`event.next`/`app.interactive`）+ macOS Cocoa 壳 + `--window`/`--events`；引擎事件循环把 hover/active/focus 送入 `StyleEnv`，命中测试在 `engine/layout/hit.mbt`；`showcase.html` 增加 `.tilt-stage:hover .tilt-card`（左/右卡 hover 倾斜）；`interactive.html` 加 `hn-spin`（cube 18°/s）/`hn-wave-speed`（mesh 1.2 rad/s）；`hover.events` 合成指针脚本。
- **动画**：`<hn-scene hn-spin>`, `<hn-scene hn-spin-x>`, `<hn-mesh hn-spin>`, `<hn-mesh hn-wave-speed>`；`hn-bench` 用 `t=i*16ms`；窗口用真实 `now_ms`。
- **性能（1280×880，Apple M4）**：hover-only 稳态 33–45 ms/帧；动画交互页 30–32 ms/帧；bench（动画、cache off）31–32 ms/帧。优化：圆角不透明行段（2D 35→11 ms）、组件离屏缓存 + `blit_image_1to1`（hover 缓存命中 9/12 等）、背景单次拷贝。**hover ≤25 ms 目标未完全达到**（详见 `docs/phase1-window-input.md` §5）；M4 目标 60 fps。
- **验证**：`spikes/window/run_e2e.sh` 146/146（含 cocoa_probe 61/61）；Phase 0 回归 114/114；引擎 native 57/57；窗口 `--out` 与 headless 逐字节一致；MoonBit host 同。截图：`screenshots/interactive.png`（hover 右卡）。
- **边界**：真窗 OS 级真实键鼠在本机锁屏环境需解锁桌面人工验收（步骤见 `host/README.md`）；无 resize/HiDPI/IME/transition；CSS 3D 仍为 tilt-card 映射。

## 8. M2 文本升级（2026-12-18）

- 文本已从 8×12 位图升级为宿主 `hn:os/text`（CoreText shaping/光栅 + 引擎字形缓存），CSS 布局接入 IFC/自动换行/行高/对齐；`showcase.html` 增 `* { box-sizing: border-box; }`、`.page { line-height: 1; }` 以保持原构图（面板标签不再换行）；`screenshots/{showcase,interactive,bench}.png` 已用 M2 引擎重出。
- 性能（1280×880）：bench 动画（cache off）≈30.5 ms/帧；hover 稳态 ≈45 ms/帧（文本 shaping 缓存命中；仍受卡片重渲染/合成主导）；one-shot showcase paint ≈106 ms（warm；含 PPM 解码/文本栅格化）。
- 边界：C99 文本口径与本引擎不同（见 `docs/phase1-text-layout.md` §5）；伪 3D 的 3D 映射/缓存不变；M4 继续性能（60fps）与通用 CSS 3D。
