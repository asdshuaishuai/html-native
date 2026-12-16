# spikes/3d — 伪 3D 样张与软光栅基准

> 目标（用户本轮）：基于 CSS + wasm 的基准高性能伪 3D 组件，实现基本 3D 图像效果与网格（v0.5 §5/§8）。
> 实现位置：`engine/render/`（2D + 3D 软光栅）、`engine/scene/`（数学/相机/网格/场景/伪 3D/CSS 3D）；
> 本文是 `spikes/3d/` 的样张说明、基准报告、优化建议与诚实口径。API 见 [`engine/RENDER.md`](../../engine/RENDER.md)。

## 1. 交付物

```
spikes/3d/
├── README.md                 本文件（样张 + 基准 + 优化路线 + 口径）
├── run_samples.sh            生成 5 张 PPM 样张并转 PNG（native release）
├── run_bench.sh              跑 native + wasm 基准（可传 native|wasm|all）
├── run_all.sh                样张 + 基准 + 生成对比表
├── tools/ppm2png.py          PPM→PNG（Pillow；仅查看/文档用，不参与引擎）
├── tools/bench_table.py      合并 native/wasm 结果输出 markdown 表
└── out/
    ├── tilt_card.{ppm,png}           倾斜图片卡（960×640）
    ├── image_mesh.{ppm,png}          图片细分网格波浪（960×640）
    ├── image_mesh_wire.{ppm,png}     网格 + 线框（960×640）
    ├── cube.{ppm,png}                六面贴图立方体（900×640）
    ├── scene_showcase.{ppm,png}      Scene 场景图（960×640）
    ├── bench_native_release.txt      native release 原始数据
    └── bench_wasm_release.txt        wasm release（wasmtime）原始数据
```

样张均使用 `demos/pseudo3d/assets/{card,mesh,cube}.ppm` 真实纹理（资产缺失时自动退回程序纹理），PPM 为引擎原生输出，
PNG 由 `tools/ppm2png.py` 转换（便于查看）。**样张里的所有 3D 效果（透视、纹理、光照、深度、混合、圆角/边框/高光/阴影/叠层、
网格波浪/法线/线框、六面贴图、场景图）均由 `engine/render` + `engine/scene` 的 wasm 兼容纯 MoonBit 代码计算**，
未使用 WebGL/GPU/外部图像库/外部 MoonBit 运行时包。

### 样张说明

| 样张 | 内容 | 验证点 |
|---|---|---|
| `tilt_card` | `card.ppm` 贴在透视 3D 卡片上：rotateY 20° / rotateX -9° / rotateZ -1.5°，圆角 + 白色细边框 + 斜向高光带 + 2D 柔影 + 2 层叠层（先画正面再画背层，深度测试只着色露出边缘） | 透视纹理映射、圆角 alpha 抗锯齿、alpha 混合、z-buffer 层间遮挡、高光/阴影/叠层参数化 |
| `image_mesh` | `mesh.ppm` 贴到 64×44 细分网格（5,632 三角形），波浪 `amp=0.17/freq=2.3/phase=1.1` + 鞍形扭曲 0.10 + rotateX -12°；解析法线 + Lambert/Blinn-Phong 双面光照 | 细分网格、波浪/扭曲位移、透视校正 UV、解析法线光照、深度 |
| `image_mesh_wire` | 40×28 网格（2,240 三角形）+ 线框叠加（alpha 混合 DDA），更强波浪/扭曲 | 线框叠加、网格密度与形变 |
| `cube` | `cube.ppm` 贴 6 面；rotateX -22° / rotateY -34° / rotateZ 3°；光照 + 背面剔除（12 提交/6 剔除）+ 2D 地面柔影 | 六面贴图、面法线光照、背面剔除、透视 |
| `scene_showcase` | Scene 场景图：10×10 棋盘地板（`Mesh::grid` + checker 纹理）、球（48×28 + 程序纹理 + 高光）、圆柱、立方体（cube 贴图）；轨道相机 yaw 28°/pitch 16°/fov 38°，工作室光（环境 + 2 方向光）；3,077 三角形/96 剔除 | 场景图、相机、网格生成、光照、纹理、深度、近平面裁剪路径 |

## 2. 复现

```bash
cd engine
moon test --target native render scene             # 21 tests 全过
bash ../spikes/3d/run_samples.sh                   # 样张 → spikes/3d/out/
bash ../spikes/3d/run_bench.sh all                 # native + wasm 基准
python3 ../spikes/3d/tools/bench_table.py ../spikes/3d/out   # markdown 对比表
```

或单跑：
```bash
cd engine
MOONBIT_ALLOCATOR=system moon run --target native --release scene/bench | tee ../spikes/3d/out/bench_native_release.txt
moon build --target wasm --release scene/bench
wasmtime _build/wasm/release/build/scene/bench/bench.wasm | tee ../spikes/3d/out/bench_wasm_release.txt
```

> **native release 链接坑**：本机 MoonBit 工具链（`0.1.20261104`）native release 缺 mimalloc 库（`_mi_malloc` 未定义）；
> 设 `MOONBIT_ALLOCATOR=system` 即可链接（debug 构建不需要）。脚本已设置。wasm release 无此问题。
> 另：引擎 module 根 `moon test` 会尝试 native 编译 `cmd/engine`（含 wasm-only `hn:os` import），故单测按包跑
> `moon test --target native render scene`（`cmd/` 属 lead，未改）。

## 3. 基准方法与口径（先看这里）

- **代码**：`engine/scene/benchlib.mbt`（工作负载）+ `engine/scene/bench/`（驱动）。**native 与 wasm 跑同一份源码**。
- **计时**：驱动用 `CLOCK_MONOTONIC`（native `clock_gettime`；wasm 用 WASI P1 `clock_time_get`，仅存在于 `scene/bench` 可执行包，
  不进入引擎库/`engine.wasm`）。`bench_prepare` 建纹理/网格/Canvas/烘焙卡面，**不计时**；`bench_frame(runner, i)` 渲染第 i 帧
  （旋转/波浪相位随 i 推进），先 warmup 2 帧，再计 24 个稳态帧，取平均。耗时含每帧的 z-buffer 分配（1280×720 实测 ~0.06 ms）、
  背景清区域、2D 阴影、线框等组件全部工作。
- **纹理**：全部程序生成（`make_demo_art(720,440)`、`(640,420)`、`(512,512)`×6、`(384,384)`×6、`(512,256)`、`(1280,720)` 等），
  含 alpha（255）与高频细节；**不读文件**，保证 native/wasm 同口径、确定性。真实图片贴图成本主要仍是像素采样（尺寸相近时同量级）。
- **数值**：`avg_ms` = 24 帧总耗时 / 24；`FPS = 1000 / avg_ms`；`tris` 为每帧提交三角形数；`pixels` 为最后一帧 `pixels_shaded`
  （通过覆盖 + 深度测试、进入着色/写出的像素数）。
- **构建**：native `--release`、wasm `--release`（`moon build --target wasm --release`）。native 用 system allocator（见上）；
  wasm 由 **wasmtime 48.0.2**（WASI P1）在 Apple Silicon 上执行，**不是浏览器**（浏览器 V8 TurboFan/Liftoff 可能更快或更慢，需 host 侧复测）。
- **环境**：Apple M4（10 核）/ 24 GB / macOS Darwin 27.4.0 arm64；`moon 0.1.20261104`；`wasmtime 48.0.2`。
  单线程、标量（无 SIMD / 无 GPU）。
- **重复性**：同机重复运行波动约 ±3–8%（个别高负载 native 用例约 ±10%；wasm 抽测 ±3%）；下表为 `out/bench_*_release.txt` 一次完整运行。
- **不是**：不是浏览器内实测、不是 GPU 对比、不是完整页面（解析/布局/文本/合成）端到端耗时；只测渲染组件本身。

## 4. 结果（release，24 帧均值）

| # | 用例 | 分辨率 | 三角/帧 | native ms | native FPS | wasm ms | wasm FPS | 像素/帧 |
|---|---|---|---:|---:|---:|---:|---:|---:|
| 0 | tilt_card 800x600 (cached surface) | 800x600 | 6 | 11.31 | 88.4 | 30.39 | 32.9 | 240118 |
| 1 | tilt_card 800x600 (surface rebuilt/frame) | 800x600 | 6 | 18.29 | 54.7 | 50.39 | 19.9 | 237431 |
| 2 | image_mesh 640x360 32x24 lit+bilinear | 640x360 | 1536 | 10.09 | 99.1 | 19.77 | 50.6 | 144692 |
| 3 | image_mesh 800x600 32x24 lit+bilinear | 800x600 | 1536 | 19.30 | 51.8 | 39.66 | 25.2 | 293654 |
| 4 | image_mesh 800x600 64x48 lit+bilinear | 800x600 | 6144 | 19.55 | 51.2 | 42.34 | 23.6 | 293702 |
| 5 | image_mesh 800x600 96x72 lit+bilinear | 800x600 | 13824 | 23.83 | 42.0 | 46.28 | 21.6 | 293710 |
| 6 | image_mesh 1280x720 32x24 lit+bilinear | 1280x720 | 1536 | 33.43 | 29.9 | 76.54 | 13.1 | 578750 |
| 7 | image_mesh 1280x720 64x48 lit+bilinear | 1280x720 | 6144 | 38.47 | 26.0 | 80.09 | 12.5 | 578797 |
| 8 | image_mesh 1280x720 96x72 lit+bilinear | 1280x720 | 13824 | 38.22 | 26.2 | 84.40 | 11.8 | 578796 |
| 9 | image_mesh 800x600 64x48 unlit+bilinear | 800x600 | 6144 | 10.13 | 98.7 | 25.42 | 39.3 | 293702 |
| 10 | image_mesh 800x600 64x48 lit+nearest | 800x600 | 6144 | 17.90 | 55.9 | 36.33 | 27.5 | 293702 |
| 11 | image_mesh 800x600 64x48 lit+wireframe | 800x600 | 6144 | 22.59 | 44.3 | 46.28 | 21.6 | 293702 |
| 12 | cube 640x360 (6 faces, lit, cull) | 640x360 | 12 | 3.62 | 276.1 | 9.14 | 109.4 | 63424 |
| 13 | cube 800x600 (6 faces, lit, cull) | 800x600 | 12 | 10.04 | 99.6 | 24.34 | 41.1 | 176194 |
| 14 | cube 1280x720 (6 faces, lit, cull) | 1280x720 | 12 | 14.60 | 68.5 | 37.79 | 26.5 | 253720 |
| 15 | scene 640x360 (sphere+cyl+box+floor) | 640x360 | 3077 | 11.73 | 85.2 | 26.06 | 38.4 | 239475 |
| 16 | scene 800x600 (sphere+cyl+box+floor) | 800x600 | 3077 | 26.38 | 37.9 | 59.77 | 16.7 | 603016 |
| 17 | scene 1280x720 (sphere+cyl+box+floor) | 1280x720 | 3077 | 42.36 | 23.6 | 96.59 | 10.3 | 958058 |
| 18 | fill 1280x720 1x1 unlit bilinear | 1280x720 | 2 | 18.10 | 55.2 | 45.77 | 21.9 | 649904 |
| 19 | fill 1280x720 1x1 lit bilinear | 1280x720 | 2 | 40.61 | 24.6 | 79.79 | 12.5 | 649904 |
| 20 | css_layer 800x600 rotateY 24 (affine-ish) | 800x600 | 2 | 4.84 | 206.7 | 11.65 | 85.8 | 178686 |
| 21 | css_layer 800x600 rotateY 64 (strong perspective) | 800x600 | 2 | 2.63 | 379.5 | 6.26 | 159.8 | 87685 |

（原始文件：`out/bench_native_release.txt`、`out/bench_wasm_release.txt`；`tools/bench_table.py` 可重新生成此表。）

### 4.1 怎么读这些数字

1. **填充率主导，不是三角形数**：`image_mesh` 800×600 从 32×24（1.5k 三角）到 96×72（13.8k 三角），wasm 仅 39.7 → 46.3 ms
   （+17%），而 640×360 → 800×600 → 1280×720 像素数 1.4×/3.5×，耗时 19.8 → 42.3 → 84.4 ms 近似线性。瓶颈是**每像素成本**。
2. **光照成本**：800×600 64×48 无光 25.4 ms vs 受光 42.3 ms（wasm，+67%）；1280×720 单 quad 无光 45.8 vs 受光 79.8 ms（+74%）。
   受光路径每像素要做法线/V 归一化、2 盏方向光、Blinn-Phong 半程向量与高光幂。伪 3D 卡片/网格默认无光（`lit=false`）或可关。
3. **纹理过滤**：nearest 36.3 vs bilinear 42.3 ms（800×600 64×48 lit，wasm，bilinear +17%）——定点双线性已比浮点实现便宜，但仍非零。
4. **线框**：+9%（42.3 → 46.3 ms），因为逐三角形 DDA 边（含共享边重复绘制）。
5. **卡片**：缓存卡面 30.4 ms；每帧重建卡面 50.4 ms（+66%，烘焙 672×411 像素的圆角/边框/高光/cover 采样）。
   卡片本身 3 层 quad + 2D 柔影 + 背景清屏；先画正面后画背层使着色像素从 678k 降到 240k（约 2.8×），是最大的单点优化。
6. **场景**：800×600 3,077 三角 59.8 ms（约 603k 像素，含球/圆柱/棋盘受光 + 纹理 + 高光）；比 800×600 图片网格 42.3 ms 更贵，
   因受光 + 高光 + 更多重叠/采样（球/圆柱覆盖率大、纹理采样 2 次+）。`scene` 当前每帧也包含相机更新（可忽略）。
7. **CSS 3D 图层**：`render_css_image_layer` 单 quad 800×600 11.7 ms（24°）/ 6.3 ms（64°，投影面积更小），很轻——可作为 CSS 3D 图层的通用光栅路径。
8. **native 比 wasm 快约 2.0–2.8×**（同一份源码、release）；native 用于快速迭代与逻辑验证，**wasm 数据才是本项目的目标口径**。

### 4.2 结论（诚实版）

- **达到交互/60 FPS 级的范围**：`image_mesh` 640×360（50 FPS wasm）、`cube` 640×360（109 FPS）与 800×600（41 FPS）、
  `css_layer` 800×600（86 FPS）、`scene` 640×360（38 FPS）。这些适合作为页面里的伪 3D 组件（不是全屏占满）。
- **800×600 全屏**：tilt_card 33 FPS、image_mesh 24 FPS、cube 41 FPS、scene 17 FPS。**未达到 60 FPS**。
- **1280×720 全屏受光**：11–13 FPS（fill/网格/场景）；1280×720 单 quad unlit 22 FPS，说明仅"填满 65 万像素 + 双线性采样"
  在标量 wasm 下就约 46 ms。要全屏 60 FPS 需要更激进的路线（降分辨率上采样、SIMD、tile 并行、GPU 路径），见 §6。
- 这些是 **wasmtime 48 CLI** 上测得；浏览器 wasm 引擎、不同 CPU、是否启用 SIMD/多线程都会变；接入 host 后用同一 `bench_prepare/bench_frame` 复测（见 §5）。

## 5. 在 host / lead 侧调用基准（wasm 可调用入口）

`engine/scene/benchlib.mbt` 的入口不依赖任何文件/时钟，lead 的 wasm 宿主可直接调用：

```moonbit
// 在 wasm 引擎内（如 lead 的 cmd/engine 或 bench 命令）：
let n = @scene.bench_case_count()                 // 22
let name = @scene.bench_case_name(i)
let runner = @scene.bench_prepare(i)              // 建资源（不计时）；runner.name/width/height/tris 可读
let _ = @scene.bench_frame(runner, 0)             // warmup
let t0 = hn_now_ms()                              // host 的 hn:os/time 或 lead 侧计时
for f in 1..<24 { let st = @scene.bench_frame(runner, f) }   // 返回 RenderStats
let t1 = hn_now_ms()
// avg_ms = (t1 - t0) / 23；FPS = 1000 / avg_ms
```

`scene/bench` 驱动（`run_bench.sh`）就是上述循环 + 本地时钟；`out/bench_wasm_release.txt` 即该驱动在 wasmtime 下的输出。
`scene/bench` 会引入 WASI `clock_time_get` import，但它是独立可执行包，**不会**进入 `engine.wasm`；`engine.wasm` 只新增纯计算代码。

## 6. 优化记录与路线

### 6.1 已做（实测有效；wasm 数据来自同一 bench 运行）

| 优化 | 说明 | 效果（wasm 600/720p 关键用例，ms） |
|---|---|---|
| 光栅循环改平面方程增量 | 半平面覆盖 + 所有插值属性（z、1/w、u·inv_w、v·inv_w、法线·inv_w、世界坐标·inv_w）按屏幕空间仿射函数逐行/逐像素累加；覆盖测试无需重心权重乘法；三角形统一面积>0 省符号乘 | mesh 800×600 64×48 lit 77.3 → 42.3；fill lit 1280×720 164.6 → 79.8；scene 800×600 111.4 → 59.8；tilt 94.4 → 30.4（含下两项） |
| 高光幂改整数快速幂 | `powf(ndoth, shininess)` 逐像素软件 pow → 指数取整 + 平方-乘法（32 次幂仅 5 次平方+1 次乘）；`shininess` 语义：取整 1..256 | lit fill 164.6 → 79.8（与上一项共同） |
| 卡片先画正面再画背层 | 正面写 z；背层被遮像素在 z 测试直接丢弃，只着色露边（视觉相同，叠层在正面后面） | tilt 着色像素 678k → 240k；47.5 → 10.7 ms native（wasm 94.4 → 30.4） |
| 双线性采样 8.8 定点整数化 | 避免 16 次 int→float 与浮点权重；整数乘加+移位；`clamp` 到 0..255 | 约 −5–8%（bilinear mesh/卡片） |
| 2D SDF 内部免 sqrt | `sdf_round_rect` 在 qx<=0&&qy<=0 时直接线性返回（覆盖大多数阴影/圆角内部像素） | 柔影与圆角小幅下降（tilt 47.5→… 与层序共同） |
| 计数改局部累加 | `pixels_*` 计数在循环内用局部变量，三角形结束写回 | 减少内层内存别名/写回 |

> 首版（优化前）wasm 数据：tilt 94.4 / rebuild 116.7；mesh 800×600 64×48 lit 77.3、unlit 42.0、nearest 71.3、wire 84.3；
> 1280×720 64×48 lit 153.6；fill unlit 82.6 / lit 164.6；cube 800×600 46.7；scene 800×600 111.4；css 20.8。
> 优化后对应：30.4 / 50.4 / 42.3 / 25.4 / 36.3 / 46.3 / 80.1 / 45.8 / 79.8 / 24.3 / 59.8 / 11.7（≈2.0–3.1×）。
> native 同趋势（如 tilt 47.5→10.7、fill lit 130.5→36.3、mesh 64×48 54.6→18.8、scene 800×600 68.1→26.1）。

### 6.2 下一步建议（按预期收益/成本）

1. **降分辨率 + 上采样（最实际的 60 FPS 路线）**：按 0.75×/0.5× 渲染到离屏 Canvas 再双线性 blit 到目标区域；填充成本按面积平方下降
   （0.5× → 约 1/4 像素），视觉在倾斜卡片/网格上可接受；可作为组件参数 `render_scale`（0.5/0.75/1.0）。
2. **不透明纹理 alpha 快路径**：本仓库贴图/卡面多数不透明（或 alpha 仅 0/255）；给 `Image`/`Material` 增加 `opaque` 标记后，
   跳过 alpha 双线性插值与 clamp（约省 1/4 采样工作 + 混合分支），并允许直接 RGB 写入。预计 unlit 贴图路径 −15–25%。
3. **SIMD（wasm `v128`）**：水平 4 像素批处理覆盖测试/属性累加/双线性（4 通道打包 RGBA）——MoonBit `v128` 为实验特性，
   需先在工具链验证；预期 2–4×。当前未启用。
4. **tile / 多线程**：把视口切成水平带或 64×64 tile 分给 worker（wasm threads 实验性；或 host 侧多实例/多线程各自渲染 tile 再合并）。
   适合大分辨率场景；引擎当前单线程。
5. **减少每像素调用开销**：wasm 中 `to_f`/`clamp`/`Float::from_int` 等小方法若未内联会累积成显著成本；
   可在热点内联/用 `Int` 定点运算替代 float（例如覆盖测试与插值的整数化），并减少 `Color` 结构体返回（输出直接写）。
6. **着色特化**：把 1 灯/2 灯、无高光/有高光、`double_sided` 在三角形级分派为更少分支的循环；高光改半精度/查表或 `1/sqrt` 近似；
   法线归一化用近似 rsqrt；`shade_lit` 当前 20 参数调用可内联到循环。
7. **几何/遮挡**：节点级视锥剔除、三角形 bbox 在近裁剪前预拒绝、场景静态节点合批、透明层预排序；线框共享边去重（当前每三角 3 边，共享边画 2 次）。
8. **纹理缓存**：bilinear 采样前预乘/转为 `FixedArray[UInt32]` 打包 RGBA（一次解包 4 通道），或对固定 UV 仿射区域用增量采样（步进 u/v 查表）；
   卡片表面/静态图片缓存为纹理（已支持 `surface`）。
9. **阴影/卡面**：(a) 2D 柔影降采样或缓存为 sprite（仅旋转变化时按投影包围盒拉伸）；(b) 卡面烘焙只在内容/尺寸/样式变化时做（`surface` 缓存）；
   (c) 叠层数默认 1–2。
10. **GPU 路径**：按 v0.5 §5.4/§8.3，`hn:os/gpu` 命令缓冲（tris/texture/depth/blend）接同一 `RasterVertex`/`Material` 语义，
    软光栅作 oracle 对账；全屏 60 FPS 最终需 GPU 或降分辨率。

### 6.3 性能预算视角

- 640×360 组件（约 23 万像素）：wasm 约 10–26 ms/帧（cube 9 / mesh 20 / card ~? / scene 26），可 38–109 FPS；
  页面里通常只占部分区域（如 480×300 卡片 ≈ 14 万像素），实际帧耗按像素比例更低（估算 12–20 ms）。
- 800×600 整组件（48 万像素）：30–60 ms/帧；若 60 FPS 是硬指标，建议 `render_scale=0.5–0.75` 或限制组件物理分辨率/降低 `lit`。
- 1280×720 全屏：当前仅适合静帧/演示或 GPU；不要用标量软光栅每帧全屏重绘受光网格。

## 7. 已知缺口

见 [`engine/RENDER.md`](../../engine/RENDER.md) §9（文本、3D 拾取、阴影贴图、MSAA、mipmap、SIMD、GPU、动画系统等；OBJ 最小子集已实现）。
与基准相关的主要缺口：未测浏览器 wasm（以 wasmtime 为准）、未做 SIMD/tile/多线程对比、未做降分辨率上采样实测、
真实照片贴图与程序纹理的缓存行为差异未单独测、`moon test` 根级受 `cmd/engine`（lead 侧 wasm-only 包）影响按包跑。

## 8. 数据文件与派生

- `out/bench_native_release.txt` / `out/bench_wasm_release.txt`：驱动原始 `CASE|...` 行 + 环境头（日期/机器/命令）。
- `out/bench_*.txt` 为一次完整运行；本 README 的表格由 `tools/bench_table.py` 生成（可复跑核对）。
- 样张 PPM 为 8-bit RGB（丢弃 alpha）；需要 alpha 的测试/合成直接读 `Canvas.pixels`（RGBA8 非预乘）。
