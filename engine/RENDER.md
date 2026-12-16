# engine/render + engine/scene — 软件渲染、3D 场景与伪 3D 组件（v0.5 §5/§8）

> 纯 MoonBit，无 C/WGPU/WebGL 依赖；`--target native`（测试/样例/CPU 基准）与 `--target wasm` 均可编译。
> 3D 计算（顶点变换、近平面裁剪、光照、光栅化、纹理、深度、混合）全部在 wasm 内完成；软光栅是规范实现。
> 本文覆盖 `engine/render/`、`engine/scene/`、`engine/scene/{samples,bench}/` 和 `spikes/3d/`。
> 性能数据与优化路线详见 [`spikes/3d/README.md`](../spikes/3d/README.md)；样张在 `spikes/3d/out/`。

## 1. 一眼看懂

```moonbit
// 把一张图片渲染成透视倾斜卡片到 Canvas 的 (x,y,w,h) 区域
let canvas = @render.Canvas::new(960, 640)          // 或 Canvas::from_pixels(w,h,你的RGBA缓冲)
canvas.fill_linear_gradient(0, 0, 960, 640, @render.hex(0x0B0E13), @render.hex(0x1A2140), 160.0)
let img = @render.Image::from_ppm(read_ppm_bytes)    // 或 Image::from_rgba(w,h,pixels)
let o = @scene.TiltCardOpts::new(@render.Viewport::new(80, 80, 800, 480))
o.image = Some(img)
o.rotate_y = 20.0; o.rotate_x = -9.0; o.layers = 2; o.shine = 0.5
o.background = @render.transparent()                 // 透出已有像素（2D 背景/页面合成）
let st = @scene.render_tilt_card(canvas, o)          // 只改 vp 区域；返回像素/三角形统计
// canvas.pixels 是 RGBA8 非预乘 FixedArray[Byte]（行主序）；直接交给 host present
```

当前样张（`spikes/3d/out/*.png`，PPM 同目录）：`tilt_card`（真实图片纹理 + 透视/圆角/边框/高光/柔影/叠层）、
`image_mesh`（64×44 细分网格波浪 + 光照）、`image_mesh_wire`（网格线框）、`cube`（cube.ppm 贴 6 面 + 光照 + 剔除）、
`scene_showcase`（Scene 场景图：棋盘地板 + 球 + 圆柱 + 立方体 + 轨道相机 + 工作室光）。

## 2. 包与文件

| 文件 | 内容 |
|---|---|
| `render/color.mbt` | `Color`（RGBA8 非预乘）、`Image`、`Filter::{Nearest,Bilinear}`、定点双线性采样、`Image::from_rgba` |
| `render/canvas.mbt` | `Canvas`（RGBA8 + clip 栈）、`Viewport`、2D：`clear/clear_rect/fill_rect/fill_round_rect/stroke_round_rect/fill_circle/fill_soft_round_rect/fill_linear_gradient/blit_image/blit_image_cover/draw_line`、`push_clip/pop_clip`、`from_pixels/from_canvas/to_image` |
| `render/raster.mbt` | `Rasterizer`（z-buffer + 平面方程增量光栅）、`RasterVertex`、`Material`、`DirLight`、`Lighting`、Blinn-Phong 光照（整数快速幂）、背面剔除、线框、alpha 混合、统计计数 |
| `render/ppm.mbt` | `Canvas::to_ppm` / `Image::to_ppm` / `rgba_to_ppm`（P6）；`Image::from_ppm`（纯 MoonBit 解码 P6） |
| `scene/math.mbt` | `Vec2/3/4`、`Mat4`（列主序）、TRS、perspective/ortho/lookAt、normal_matrix、rotate_axis/euler、`smoothstep/lerp_f` |
| `scene/camera.mbt` | `Camera::{perspective,ortho,orbit}`、view/projection、`anim_spin/anim_sway/orbit_camera_animated` |
| `scene/mesh.mbt` | `Mesh`（positions/normals/uvs/indices）+ 内置 `plane/box/sphere/cylinder/grid`、`transform`、`recompute_normals`、**OBJ 最小子集** `Mesh::from_obj`/`parse_obj` |
| `scene/textures.mbt` | 程序纹理：`hsl_color`、`make_gradient_image`、`make_demo_art`、`make_checker_image`（测试/占位/基准用） |
| `scene/scene.mbt` | `Scene`/`SceneNode` 节点层级、`Scene::{add_node,add_child_node,set_node_transform,use_studio_light,clear_lights,set_ambient,add_dir_light}`、`render_scene`、`RenderStats` |
| `scene/pseudo3d.mbt` | `TiltCardOpts`/`render_tilt_card`/`make_card_surface`、`ImageMeshOpts`/`render_image_mesh`、`CubeOpts`/`render_cube` |
| `scene/css3d.mbt` | CSS 3D 矩阵/投影/transform-origin/perspective-origin、`css_layer_matrix`、`css_hit_test`、`css_depth`、`render_css_image_layer` |
| `scene/benchlib.mbt` | 基准工作负载：`BenchRunner`、`bench_prepare`、`bench_frame`、`bench_case_count/name` |
| `scene/samples/` | native-only 样例生成（`supported_targets="native"`，wasm 构建自动跳过；libc 文件 IO 只在此处） |
| `scene/bench/` | 基准驱动（native + wasm 同一份源码；native `clock_gettime` / wasm WASI `clock_time_get` 仅在此包） |
| `spikes/3d/` | 样张/基准输出、运行脚本、基准报告与优化建议 |
| `render/*_test.mbt`、`scene/scene_wbtest.mbt` | 20 个单测（见 §8） |

> 引擎库 `render/`、`scene/` **不含** C FFI、WASI 额外 import、println、文件 IO；`samples/` 与 `bench/` 是独立可执行包。

## 3. 统一口径（很重要）

- **像素**：RGBA8，**非预乘**（straight alpha），行主序，行 0 在顶部；`pixels[(y*width+x)*4 .. +4]`。
  `Canvas::pixels` 是 `FixedArray[Byte]`，可直接 `#borrow` 传给 `hn:os/frame.present`。
  `Canvas::from_pixels(w, h, pixels)` 可零拷贝包装 lead 已有帧缓冲（渲染直接写进去）。
- **坐标**：画布/2D：x 向右、y 向下，整数像素格 `[x, x+w) × [y, y+h)`。
  3D 世界：右手系，X 右、Y 上、Z 朝观察者；相机在 `eye` 看向 `target`，view 空间看 -Z。
  屏幕映射：`sx = (ndc_x*0.5+0.5)*vp.w`，`sy = (0.5-ndc_y*0.5)*vp.h`，NDC z ∈ [0,1]（0 近）。
- **纹理 UV**：u 向右、v 向下，(0,0)=图像左上角；越界 clamp。`Mesh::plane` 的 +Y 是图片顶部。
- **正面/剔除**：世界空间逆时针（CCW）三角形投影到 y 向下屏幕后有向面积为负；
  `Rasterizer::cull=true` 时剔除有向面积 `>= 0` 的三角形。内置 box/sphere/cylinder/grid 正面均 CCW 朝外。
- **z-buffer**：NDC 深度（0 近、1 远），初始 1.0；深度测试 `z < zbuf`；`alpha >= 250` 且 `depth_write` 时写深度。
- **透明**：`alpha=255` 直接写；`alpha<255` 与画布已有像素做 straight-alpha over 混合（`alpha=0` 跳过）。
  不做预乘；半透明边缘不做颜色去污（card surface 边缘 alpha 抗锯齿已足够）。
- **伪 3D 旋转字段**（`TiltCardOpts`/`ImageMeshOpts`/`CubeOpts` 的 `rotate_x/y/z`）：采用 **CSS 视觉约定**：
  `rotate_x` 正值 = 顶边后仰；`rotate_y` 正值 = 右边后仰；`rotate_z` 正值 = 屏幕顺时针。
- **CSS 3D 矩阵**（`css3d.mbt`）：作用于 CSS 局部坐标（x 右、y 下、z 朝观察者），`css_rotate_x/y/z` 公式与 CSS 规范一致；
  `css_perspective(d)`：`w' = 1 - z/d`。详见 §6。
- **颜色**：`Color{r,g,b,a}` 0..255；`hex(0xRRGGBB)`、`rgb`、`rgba`、`with_alpha`、`scale`、`mix`。
- **Viewport/合成**：所有 3D/伪 3D 渲染只影响 `Viewport` 区域（内部 `push_clip`，与已有 clip 求交）；
  `background` alpha>0 时先 `clear_rect` 清该区域（不透明底），alpha=0 时保留已有像素（便于先画 2D 背景或与页面合成）。
- **错误处理**：无异常；越界坐标/尺寸自动 clamp/忽略；零面积三角形剔除；`Image::from_ppm` 失败返回 `None`。

## 4. `hn/engine/render` API

### 4.1 Color / Image

```moonbit
let c = @render.hex(0x0B0E13)            // 不透明
let a = @render.rgba(255, 255, 255, 70)  // 带 alpha
@render.rgb(r, g, b) / @render.transparent()
c.with_alpha(a) / c.scale(f) / @render.Color::mix(c0, c1, t)

let img = @render.Image::new(w, h, color)
let img = @render.Image::from_rgba(w, h, rgba_fixedarray)   // 复用数组，不拷贝
let img = @render.Image::from_ppm(bytes)                     // P6 → Image?；失败 None
img.width / img.height / img.pixels                          // RGBA8 非预乘
img.get_pixel(x, y) / img.set_pixel(x, y, color)
img.sample(u, v, @render.Filter::Bilinear)                   // 8.8 定点双线性；Nearest 也可
```

纹理来源：宿主/lead 的 PNG/资产管线解码成 RGBA8 → `Image::from_rgba`；或 PPM 资产/样张 → `Image::from_ppm`；
程序生成用 `scene.make_demo_art` / `make_checker_image` / `make_gradient_image`。

### 4.2 Canvas（2D + 帧缓冲）

```moonbit
let c = @render.Canvas::new(w, h)                     // 透明（全 0）
let c = @render.Canvas::from_pixels(w, h, my_pixels)  // 包装已有 RGBA 缓冲（共享，不拷贝）
c.width; c.height; c.pixels                           // pixels: FixedArray[Byte]
c.clear(color)                                        // 整张清屏（重置 clip；不混合）
c.clear_rect(x, y, w, h, color)                       // 清区域（不混合；场景背景用）
c.fill_rect(x, y, w, h, color)                        // alpha 混合
c.fill_round_rect(xf, yf, wf, hf, radius, color)      // SDF 解析抗锯齿
c.stroke_round_rect(xf, yf, wf, hf, radius, thickness, color)
c.fill_circle(cx, cy, r, color)
c.fill_soft_round_rect(xf, yf, wf, hf, radius, color, blur)   // 软边（阴影；smoothstep SDF）
c.fill_linear_gradient(x, y, w, h, c0, c1, angle_deg) // CSS 角度：0=向上 90=向右 180=向下
c.blit_image(img, dx, dy, dw, dh, filter)             // 整图缩放（alpha 混合）
c.blit_image_cover(img, x, y, w, h, filter)           // object-fit: cover（居中裁剪）
c.push_clip(x, y, w, h) / c.pop_clip() / c.reset_clip() // clip 栈，与当前 clip 求交
c.draw_line(x0, y0, x1, y1, color)                    // DDA 1px alpha 混合（线框用）
c.get_pixel(x, y) / c.set_pixel(x, y, color)          // 读/直接写
c.to_image() / @render.Image::from_canvas(c)          // 快照（可缓存为纹理/图层）
c.to_ppm() -> Bytes / c.rgba_bytes() -> Bytes
```

`fill_*` 与 `blit_*` 都遵守当前 clip 并做 alpha 混合；`fill_linear_gradient` 为两停靠点（需要多段可叠加两次或用 `fill_soft_round_rect` 做光斑）。

### 4.3 光栅器（3D 底层；一般用 `scene` 的高层 API）

```moonbit
@render.DirLight::new(dx, dy, dz, r, g, b)   // (dx,dy,dz)=指向光源方向，自动归一化；r/g/b=强度×颜色
@render.Lighting::new(ar, ag, ab)            // 环境光；.with_dirs([...]) 加方向光
@render.Lighting::default_studio()           // 环境 0.3/0.32/0.38 + 主光 + 冷补光（默认）

let m = @render.Material::new(color)         // 受光（Lambert + Blinn-Phong）
let m = @render.Material::unlit(color)       // 无光（UI/自发光）
let m = @render.Material::textured(img, filter) // 无光贴图；颜色乘纹理（默认白色）
// mut 字段：color, texture, filter, alpha, lit, specular, shininess(默认 32，指数取整),
//           emissive, double_sided, blend, depth_write
// 例：图片网格加光照：m.lit = true; m.double_sided = true; m.specular = 0.35; m.shininess = 24.0

// 每个顶点（屏幕坐标相对视口）：
let rv = @render.RasterVertex::new()   // x,y,z(NDC),inv_w=1/w_clip,u,v,nx,ny,nz,wx,wy,wz
let rz = @render.Rasterizer::new(canvas, vp)  // 分配 vp.w*vp.h z-buffer（清 1.0）
rz.eye_x/eye_y/eye_z = ...; rz.lighting = ...; rz.cull = true; rz.wireframe = true; rz.wire_color = ...
rz.draw_triangle(a, b, c, material) -> Bool
rz.clear_depth(); rz.reset_stats()
// 统计：tris_submitted/tris_culled/tris_rasterized/pixels_shaded/pixels_covered/pixels_blended
```

`draw_triangle` 内部：半平面覆盖（含边，无洞）→ 屏幕空间仿射增量求值（z、1/w、u·inv_w、v·inv_w、法线·inv_w、世界坐标·inv_w）
→ 透视校正还原 → 纹理采样 → 光照 → z 测试 → 写/混合。无光纯色、无光贴图、受光三条专用循环。
高光指数 `shininess` 取整后用平方-乘法快速幂（不逐像素调用 `powf`）。

## 5. `hn/engine/scene` API

### 5.1 数学 / 相机

```moonbit
@scene.vec2/vec3/vec4                        // .add .sub .scale .neg .dot .cross .length .normalize
@scene.mat4_identity / mat4_mul(a, b)        // 列主序 m[col*4+row]；a*b 先应用 b
@scene.mat4_translate / mat4_scale / mat4_rotate_x/y/z(deg) / mat4_rotate_axis(axis, deg) / mat4_euler
@scene.mat4_perspective(fov_y_deg, aspect, near, far)  // NDC z ∈ [0,1]
@scene.mat4_ortho(left, right, bottom, top, near, far)
@scene.mat4_look_at(eye, target, up)
@scene.mat4_trs(translation, rotate_deg, scale)        // T * Ry * Rx * Rz * S
m.transform_point(p) / m.transform_vec4(v) / m.transform_dir(d) / m.normal_matrix()
// 法线：nm = model.normal_matrix(); n' = nm.transform_dir(n).normalize()

let cam = @scene.Camera::perspective(eye, target, up, fov_y, near, far)
let cam = @scene.Camera::ortho(eye, target, up, height, near, far)
let cam = @scene.Camera::orbit(target, distance, yaw_deg, pitch_deg, fov_y)  // yaw=0 在 +Z
cam.eye/target/up/fov_y/near/far/ortho/ortho_height/aspect  (aspect=0 → 用视口宽高比)
cam.view() / cam.projection(aspect) / cam.view_proj(aspect) / cam.projection_for(vp)
@scene.anim_spin(t, speed_deg) / anim_sway(t, amp_deg, freq_hz, phase_deg) / orbit_camera_animated(...)
```

### 5.2 网格

```moonbit
@scene.Mesh::plane(width, height, seg_x, seg_y)    // XY 平面、法线 +Z、UV 左上原点；+Y=图片顶部
@scene.Mesh::box(sx, sy, sz)                       // 24 顶点/12 三角；面序 +Z,-Z,+X,-X,+Y,-Y
@scene.Mesh::sphere(radius, seg_lon, seg_lat)      // UV 球
@scene.Mesh::cylinder(radius, height, segs)        // 侧面 + 上下盖
@scene.Mesh::grid(size, seg)                       // XZ 地板，法线 +Y（棋盘/网格地面）
@scene.Mesh::from_arrays(positions, normals, uvs, indices)
@scene.Mesh::from_obj(source : String)   // 或 @scene.parse_obj(source)
// OBJ 最小子集：v / vt / vn / f（v、v/vt、v//vn、v/vt/vn；1-based 与负相对索引；
// 多边形按扇形三角化）；vt 的 v 自动翻转为本引擎「v 向下」；缺 vn 用面法线（flat）；缺 vt 为 (0,0)；
// 忽略 mtllib/usemtl/o/g/s 等（无 MTL/材质解析）。示例：
//   let m = @scene.Mesh::from_obj(obj_text)   // 可直接 s.add_node(m, mat, model)
mesh.vertex_count() / mesh.triangle_count() / mesh.transform(m) / mesh.recompute_normals()
mesh.positions/normals/uvs/indices                 // FixedArray；可直接改 positions 做形变
```

OBJ 约定：顶点按面展开（共享位置被复制，保留分面法线/UV）；文本按 UTF-8 编码读取（`@utf8.encode`，非 ASCII 注释安全）。

### 5.3 场景图与 `render_scene`

```moonbit
let s = @scene.Scene::new(camera)          // 默认工作室光、透明背景、cull=false
s.background = @render.hex(0x0B0E13)       // alpha=0 → 保留已有像素（合成）；>0 先清视口
s.clear_lights(); s.set_ambient(0.3, 0.32, 0.38)
s.add_dir_light(dx, dy, dz, r, g, b)       // 方向指向光源；可加多盏
s.use_studio_light()                       // 恢复默认三点式
let idx = s.add_node(mesh, material, model_matrix)                  // 返回节点索引
let child = s.add_child_node(parent_idx, mesh, material, local)     // 层级：world = parent.world * local
s.set_node_transform(idx, local_matrix)
s.camera = ...; s.cull = true; s.wireframe = true; s.wire_color = ...
let st = @scene.render_scene(canvas, s, vp)  // -> RenderStats{tris_submitted,tris_culled,tris_rasterized,pixels_shaded,pixels_covered,pixels_blended}
```

`render_scene` 管线：节点世界矩阵（父→子）→ 逐顶点 model/view 变换 + 法线矩阵 → 三角形近平面裁剪（view z = -near，
Sutherland-Hodgman）→ 投影 → 光栅（z-buffer/光照/纹理/alpha）→ 线框叠加。远平面/侧向裁剪由视口与 z 测试自然处理。
`Scene::camera.near/far` 决定裁剪与深度精度；默认 `Camera::perspective` 用调用方传入的 near/far（示例 0.05/100；伪 3D 内部用 40/6000px 或 0.08/60 世界单位）。

### 5.4 程序纹理（测试/占位/基准）

```moonbit
@scene.hsl_color(h_deg, s, l) -> Color
@scene.make_gradient_image(w, h, c0, c1, angle_deg) -> Image
@scene.make_demo_art(w, h, seed) -> Image       // 渐变+光斑+圆环+细网格+斜高光
@scene.make_checker_image(w, h, cell, c0, c1) -> Image
```

## 6. 伪 3D 组件与 CSS 3D

### 6.1 `render_tilt_card` —— 透视图片卡

`TiltCardOpts::new(vp)` 默认：`image=None`（程序占位图）、`rotate_x=-8`、`rotate_y=18`、`rotate_z=0`、`perspective=1100`（px）、
`corner_radius=0`（自动 ≈ 短边 5.5%）、`border_width=1.6`、`border_color=rgba(255,255,255,70)`、`shine=0.45`、
`shadow_alpha=0.55`、`shadow_blur=42`、`shadow_dx=12`、`shadow_dy=26`、`layers=2`、`background=transparent`。
卡片按 0.84×vp 适配并保持图片宽高比；表面纹理长边上限 900px。

实现：卡面由 `make_card_surface(opts)` 烘焙成 RGBA 纹理（cover 裁剪图片 + 上亮下暗 + 斜向高光带 + 圆角 SDF alpha + 边框）；
`render_tilt_card` 先画 2D 柔和阴影（投影包围盒 + 偏移 + `fill_soft_round_rect`），再用针孔投影把前面 + 背层（本地 +X/-Y/-Z 偏移）
作为透视四边形光栅化。**先画正面再画背层**：背层被正面遮住的像素在 z 测试处直接丢弃（只着色露出边缘），比先画背层快约 2×。
`layers=2` → 3 张 quad = 6 三角形；阴影/高光/边框/叠层均为参数化。

**性能提示**：动画只改 `rotate_*`/阴影/层数时，先 `o.surface = Some(make_card_surface(o))` 缓存卡面；
每帧重建卡面（样例 case 1）约多 0.7× 帧耗。样张用 960×640 全屏卡片。

### 6.2 `render_image_mesh` —— 图片细分网格（波浪/扭曲/倾斜/光照/线框）

`ImageMeshOpts::new(vp)` 默认：`image=None`、`background=transparent`、`grid_x=48`、`grid_y=32`、
`rotate_x=-8`、`rotate_y=0`、`rotate_z=0`、`perspective=3.2`（归一化世界单位，图像半宽=1）、
`wave_amp=0.16`、`wave_freq=2.4`、`wave_phase=0`、`twist=0`、`filter=Bilinear`、`lit=true`、
`lighting=Lighting::default_studio()`、`wireframe=false`、`wire_color=rgba(170,225,255,120)`。

- 网格：`(grid_x+1)*(grid_y+1)` 顶点；`2*grid_x*grid_y` 三角形；UV 与图片方向一致。
- 位移：`z = amp*(sin(u·2πf+φ)·cos(v·πf·0.62+0.55φ) + 0.35·sin((u+v)·2πf·0.72+1.35φ)) + twist·(u-.5)(v-.5)·4`。
- 法线：解析偏导 `N = (-2H·∂z/∂u, 2W·∂z/∂v, 4WH)`（归一化后随倾斜旋转）；`lit=true` 时做 Lambert + Blinn-Phong（双面光照），
  `lit=false` 时纯贴图（更快，见基准 case 9 vs 4）。
- 线框：`wireframe=true` 逐三角形画边（DDA、alpha 混合；不写深度，叠加在填充后；网格线框样张见 `image_mesh_wire.ppm`）。
- 动画：每帧改 `wave_phase`/`rotate_*` 再调用即可（无隐藏状态）。

### 6.3 `render_cube` —— 六面贴图立方体

`CubeOpts::new(vp)` 默认：`faces=[]`（缺省用 `make_demo_art` 程序纹理）、`rotate_x=-22`、`rotate_y=-32`、`rotate_z=0`、
`perspective=4.0`（归一化单位，立方体半边长=1）、`background=transparent`、`lit=true`、`lighting=default_studio()`、
`cull=true`、`wireframe=false`、`wire_color=rgba(170,225,255,130)`。
`faces` 顺序：`[前 +Z, 后 -Z, 右 +X, 左 -X, 上 +Y, 下 -Y]`，不足/空自动程序纹理。每个面是独立 textured quad，
带面法线（受光）与背面剔除（`rotate=0` 时 12 提交/10 剔除，仅正面；`-22/-32` 时 6 剔除，看到前/右/上三面）。
`lit=false` 时纯贴图（更快）。样张用 `cube.ppm` 贴 6 面。

### 6.4 CSS 3D（`css3d.mbt`）

```moonbit
@scene.css_perspective(d)                    // w' = 1 - z/d
@scene.css_translate3d(x, y, z) / css_scale3d(x, y, z)
@scene.css_rotate_x(deg) / css_rotate_y(deg) / css_rotate_z(deg)   // CSS 规范公式（y 向下局部坐标）
@scene.css_transform_origin(m, ox, oy, oz)   // T(o) · m · T(-o)
@scene.css_perspective_about(d, pox, poy)    // T(po) · P(d) · T(-po)
@scene.css_layer_matrix(x, y, w, h, transform, perspective,
    persp_origin_x, persp_origin_y, origin_x, origin_y) -> Mat4
// = T(po)·P(d)·T(-po) · T(x,y) · T(origin) · transform · T(-origin)  （本地 (0..w,0..h) → 屏幕像素）
@scene.css_project_point(m, x, y, z) -> Vec4          // 齐次 (x',y',z',w')
@scene.css_screen_point(m, x, y, z) -> Vec3           // (x'/w', y'/w', w')；w'<=0 在观察者后
@scene.css_project_quad(m, w, h)                      // 四角屏幕坐标
@scene.css_hit_test(m, w, h, px, py) -> Bool          // 凸四边形命中（w'<=0 返回 false）
@scene.css_depth(m, x, y) -> Float                    // z'/w'；升序 = 远→近（画家算法）
@scene.render_css_image_layer(canvas, image, vp, x, y, w, h, transform,
    perspective, persp_origin_x, persp_origin_y, origin_x, origin_y) -> RenderStats
```

- 组合示例：`transform = mat4_mul(css_rotate_y(20.0), css_rotate_x(-8.0))`（CSS 书写顺序左乘：先写的在右）。
- `render_css_image_layer` 把图片按 `css_layer_matrix` 做透视校正纹理四边形（`blend` + 四角近平面裁剪 `w'>=0.5`），
  支持旋转/缩放/translateZ/透视/transform-origin；无光照、无阴影（2D 图层语义）。
- 命中：`css_hit_test(m, w, h, px, py)`；多图层深度排序：`css_depth` 升序绘制，或直接把 transform 交给宿主/2D 路径。
- 坐标系差异：CSS 局部坐标 y 向下（元素左上角）；网格世界 y 向上。`css_rotate_x/y/z` 公式与 CSS 规范一致，
  直接作用于 CSS 局部坐标；伪 3D 组件的 `rotate_*` 字段按视觉约定映射（见 §3）。

### 6.5 与 `<hn-scene>` / `<hn-mesh>` / CSS 3D 的对接建议（给 lead）

| 页面声明 | 建议映射 |
|---|---|
| `<hn-scene camera="perspective 45deg" control="orbit">` | `Camera::perspective` / `Camera::orbit(target, distance, yaw, pitch, fov)`；`orbit` 拖动改 yaw/pitch；动画用 `orbit_camera_animated` |
| `<hn-mesh geo="box" size="1 1 1" color="#4f7cff" rotate="0 1 0 30deg">` | `Mesh::box(sx,sy,sz)` + `Material::new(hex)` + `mat4_trs`；`geo=plane/sphere/cylinder/grid` 同理 |
| `<hn-mesh src="model.obj">` | `Mesh::from_obj(obj_text)`（最小子集 v/vt/vn/f；无 MTL/材质，颜色/贴图由材质参数给） |
| `<hn-mesh>` 贴图（`<img>`/CSS background） | 解码为 RGBA → `Image::from_rgba` → `Material::textured`；或 `Image::from_ppm` |
| `<hn-light type="directional" dir=... intensity=...>` | `scene.clear_lights()` 后 `scene.set_ambient(...)` + `scene.add_dir_light(dx,dy,dz, r,g,b)`；强度乘颜色 |
| `<hn-scene background>` | `scene.background = color`（不透明清视口）或 `transparent` + 先画 2D 背景 |
| CSS `perspective()/rotateX/Y/Z/translate3d/scale3d/transform-origin` | 解析为 `Mat4` 组合 → `css_layer_matrix` 或直接 `css_hit_test`/`render_css_image_layer`；`perspective-origin` 用 `css_perspective_about` |
| CSS `transform-style: preserve-3d` + 子元素 | 每个子元素算自己的 `css_layer_matrix`；用 `css_depth` 升序绘制（或宿主深度合成）；`backface-visibility` 可用 `css_project_quad` 的绕向判断 |
| 3D 元素参与布局 | `Viewport::new(布局 x, y, w, h)` 传给组件；组件不会越界绘制（内部 clip） |
| 元素/图片卡的透视效果 | 直接 `TiltCardOpts`（`rotate_x/y/z` + `perspective` + `layers` + `shadow`） |
| 图片网格/波浪 | `ImageMeshOpts`（`grid_x/y`、`wave_*`、`twist`、`rotate_*`、`wireframe`） |
| 立方体/6 面图 | `CubeOpts`（`faces`、`rotate_*`、`cull`、`lit`） |

**接入帧缓冲**：`let c = @render.Canvas::from_pixels(w, h, frame_rgba)` 直接画进 lead 的帧缓冲；或 `Canvas::new` 后把 `c.pixels`
交给 present（`#borrow`）。`render_*` 返回 `RenderStats` 便于诊断/基准。
**图片生命周期**：`Image` 持有 `FixedArray[Byte]`（引用语义共享）；`TiltCardOpts.surface` 建议缓存；`Material.texture` 可复用。
**性能**：小/中组件（≤640×360）优先；800×600 全屏卡片/网格在 wasm 约 30–60ms/帧（见 §7），必要时降分辨率/跳过阴影/用 GPU 路径；
细节与优化路线见 `spikes/3d/README.md`。

## 7. 性能摘要（完整数据/命令/口径见 `spikes/3d/README.md`）

环境：Apple M4（10 核，24 GB），macOS Darwin 27.4.0 arm64；`moon 0.1.20261104`；`wasmtime 48.0.2`；均为 **release** 构建；
每用例 warmup 2 帧、计时 24 帧（`bench_frame` 稳态帧，不含资源准备；动画相位/旋转逐帧变化）；程序生成纹理（含 alpha），
不读文件；原生数据与 wasm 数据同一份源码；wasm 为 wasmtime 48 WASI P1 运行，非浏览器。

| 用例（8-bit 全屏填充/组件） | native ms | wasm ms | wasm FPS |
|---|---:|---:|---:|
| tilt_card 800×600（缓存卡面，6 三角形，3 层） | 11.31 | 30.39 | 32.9 |
| tilt_card 800×600（每帧重建卡面） | 18.29 | 50.39 | 19.9 |
| image_mesh 640×360 32×24 lit（1.5k 三角） | 10.09 | 19.77 | 50.6 |
| image_mesh 800×600 32×24 lit | 19.30 | 39.66 | 25.2 |
| image_mesh 800×600 64×48 lit（6.1k 三角） | 19.55 | 42.34 | 23.6 |
| image_mesh 800×600 64×48 unlit | 10.13 | 25.42 | 39.3 |
| image_mesh 1280×720 64×48 lit（6.1k 三角） | 38.47 | 80.09 | 12.5 |
| image_mesh 1280×720 96×72 lit（13.8k 三角） | 38.22 | 84.40 | 11.8 |
| cube 640×360（6 面，lit，cull） | 3.62 | 9.14 | 109.4 |
| cube 800×600 | 10.04 | 24.34 | 41.1 |
| scene 640×360（球+圆柱+盒+棋盘地板，3077 三角） | 11.73 | 26.06 | 38.4 |
| scene 800×600 | 26.38 | 59.77 | 16.7 |
| fill 1280×720 单 quad unlit | 18.10 | 45.77 | 21.9 |
| fill 1280×720 单 quad lit | 40.61 | 79.79 | 12.5 |
| css_layer 800×600 rotateY 24° | 4.84 | 11.65 | 85.8 |

解读：**填充率（像素数）× 光照/纹理成本**主导，三角形数在 1.5k–14k 区间影响较小（32×24 vs 64×48 差 ~2.5ms wasm）；
无光 vs 受光约 1.6×（800×600 mesh）；线框 +~10%；重建卡面 +~66%；native 比 wasm 快约 2.0–2.8×。
640×360 分辨率下 mesh（50 FPS）、cube（109 FPS）、css layer（86 FPS）可交互；800×600 全屏网格约 24 FPS；1280×720 全屏受光约 12 FPS。
**未达到** 全屏 800×600 受光软光栅 60 FPS（无 SIMD/GPU 的标量实现对全屏像素填充仍偏重）；已做的优化（约 2.7–3.0× 提升）
与后续路线见 `spikes/3d/README.md`。

## 8. 测试

```bash
cd engine
moon test --target native render scene   # 21 tests: 11 render + 10 scene，全部通过
```
> 说明：`moon test --target native` 在整个 module 跑会尝试 native 编译 `cmd/engine`（含 wasm-only `hn:os` import），
> 当前会报 4156；因此按包跑 `render scene`。若 lead 给 `cmd/engine/moon.pkg` 加 `supported_targets = "wasm"`（或按 target 分文件），
> 根级 `moon test --target native` 即可全量跑。（`cmd/` 不在本任务写范围，未改。）

覆盖：
- `render/ppm_test.mbt`：PPM 头/字节。
- `render/canvas_test.mbt`：fill/clip/alpha over、圆角 AA、渐变、直线、图像采样（最近邻/双线性/定点）、blit/cover、透明像素不覆盖。
- `render/raster_test.mbt`：单色三角形、深度遮挡（远→近/近→远）、背面剔除、UV 四点映射（红/绿/蓝/白）、
  Lambert 光照方向（+Z 亮 / -Z 黑 / 垂直仅环境光）、alpha 混合。
- `scene/scene_wbtest.mbt`：Vec/Mat4 乘法/旋转/TRS/法线矩阵；相机 lookAt/透视/正交/orbit/NDC z 映射/动画；
  网格计数/法线/UV/法线矩阵/重算法线、OBJ 最小子集（quad/负索引/无 vn/空文件）；场景纹理 quad（四色映射、深度、子视口裁剪）；
  tilt card（vp 外不写、缓存 surface）；image mesh（三角形数、vp 裁剪、透明背景）；cube（cull 10/6、正面颜色）；
  CSS 3D（perspective/rotate、layer matrix、命中、深度键、图层渲染）；纹理/HSL/checker、PPM 往返、非法 PPM、canvas 快照。

## 9. 已知缺口 / 未做

| 项 | 状态 | 说明 |
|---|---|---|
| 文本渲染 | 未做（占位） | 本任务聚焦图像/几何/3D；文本由 `cmd/engine` 的位图字体/host 文本承担。`render` 没有字体/字形 API；后续可把 glyph 位图作为 `Image` blit 或并入 2D 图层。 |
| OBJ 加载 | 最小子集已做 | `Mesh::from_obj`：v/vt/vn/f、负索引、多边形扇三角化、vt v 翻转、缺法线用面法线；**不支持** MTL/材质/平滑组/多对象拆分/压缩索引；顶点按面展开。 |
| 通用 3D 拾取 | 未做 | 已有 CSS 3D 平面命中（`css_hit_test`）与 `css_depth` 排序；网格 ray-pick 未做。 |
| 视锥裁剪 | 仅近平面 | 近平面在 view 空间裁剪（Sutherland-Hodgman）；远/侧向由视口 bbox 裁剪 + z 测试处理；跨相机平面的超大三角形由近裁剪保证正确。 |
| 抗锯齿 | 有限 | 2D 圆角/圆/SDF 有解析 AA；3D 三角形边缘无 MSAA（1 sample/像素）；卡片圆角靠纹理 alpha 抗锯齿。 |
| 阴影 | 仅 2D 柔影 | `render_tilt_card` 用 2D SDF 柔影 + 叠层；无 shadow map / 投影阴影；`render_scene`/cube 无自阴影。 |
| 纹理 | 基础 | 单层无 mipmap；双线性/最近邻；UV clamp（无 repeat/wrap 模式）；双线性 8.8 定点、RGB 未预乘；透明边缘未去污。 |
| 光照 | Lambert + Blinn-Phong | 方向光（任意盏）+ 环境光；无点光/聚光/法线贴图/PBR/IBL；高光指数取整（1..256）。 |
| 混合/排序 | z-buffer + alpha | 透明物体按提交顺序 + z 测试；无独立透明排序/加权混合；`Material.blend` 保留字段（现在 alpha<255 自动混合，`blend` 无额外作用）。 |
| SIMD / 多线程 / tile | 未做 | 标量单线程；wasm `v128` 实验性，未启用；建议见 `spikes/3d/README.md`。 |
| GPU | 未做 | 软光栅为规范实现；`hn:os/gpu` 命令缓冲可后续按 tris/texture/depth/blend 对账。 |
| 动画系统 | 辅助函数 | 提供 `anim_spin/anim_sway/orbit_camera_animated` + 组件逐帧字段；无关键帧/缓动/时间轴（由 lead 的 CSS 动画/时钟驱动）。 |
| 通用矩阵求逆 | 仅法线 3x3 | 无非奇异 Mat4 求逆（命中测试目前用投影四边形法；需要时可补）。 |
| 性能 | 见 §7 | 全屏 800×600 受光 24 FPS（wasm）；未达 60 FPS；路线见 benchmark 报告。 |
| 原生 release 链接 | 环境问题 | 本机工具链 native release 缺 mimalloc 库 → 用 `MOONBIT_ALLOCATOR=system`；`spikes/3d/run_*.sh` 已设置。 |

## 10. 复现

```bash
cd engine
moon test --target native render scene          # 21 tests
bash ../spikes/3d/run_samples.sh                 # 5 张样张 → spikes/3d/out/*.ppm + *.png
bash ../spikes/3d/run_bench.sh all               # native + wasm 基准 → spikes/3d/out/bench_*.txt
moon check --target wasm render scene            # wasm 目标编译检查
moon build --target wasm --release               # 产物含 cmd/engine/engine.wasm 与 scene/bench/bench.wasm
```
