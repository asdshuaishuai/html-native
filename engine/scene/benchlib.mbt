// hn/engine/scene — 性能基准工作负载（纯 MoonBit；native / wasm 均可调用）。
//
// 设计：`bench_prepare(case)` 做一次性准备（纹理、网格、卡面烘焙、Canvas），
// `bench_frame(runner, i)` 渲染第 i 帧（动画相位随 i 推进）。计时交给调用方
// （bench 驱动用 WASI/native 时钟；宿主可在 wasm 侧用 hn:os/time 计时）。
// 这样可把 setup 与稳态帧耗时分开，也便于 lead 在 host 里通过 wasm 调用同一入口。
//
// 基准覆盖：
//   - tilt_card：透视图片卡（缓存卡面 / 每帧重建卡面）—— 填充 + 纹理 + 混合 + 2D 阴影
//   - image_mesh：图片细分网格（分辨率 × 网格密度 × 光照/无光 × 采样过滤 × 线框）
//   - cube：六面贴图立方体（分辨率）
//   - scene：场景图（棋盘地板 + 球 + 圆柱 + 盒子 + 相机 + 工作室光）
//   - fill：全屏贴图填充基线（1×1 网格；无光 / 受光）—— 测纹理采样 + 光照单位成本
//   - css_layer：CSS 3D 图片图层（透视旋转，`render_css_image_layer`）
//
// 纹理全部程序生成（不读文件），确保 native/wasm 同口径、确定性。

/// 单帧渲染统计（与 `render_scene`/伪 3D 函数返回的 RenderStats 同源）。
/// `BenchRunner` 的当前帧结果由 `bench_frame` 返回。

/// 基准场景准备后的运行器。`name/width/height/tris` 可读；内部状态私有。
pub struct BenchRunner {
  name : String
  width : Int
  height : Int
  tris : Int
  priv state : BenchState
}

priv enum BenchState {
  Tilt(TiltState)
  TiltRebuild(TiltRebuildState)
  Mesh(BenchMeshState)
  Cube(BenchCubeState)
  Scene(BenchSceneState)
  Fill(BenchFillState)
  Css(BenchCssState)
}

priv struct TiltState {
  canvas : @render.Canvas
  opts : TiltCardOpts
  base_ry : Float
  base_rx : Float
}

priv struct TiltRebuildState {
  canvas : @render.Canvas
  opts : TiltCardOpts
  base_ry : Float
}

priv struct BenchMeshState {
  canvas : @render.Canvas
  opts : ImageMeshOpts
  base_phase : Float
}

priv struct BenchCubeState {
  canvas : @render.Canvas
  opts : CubeOpts
  base_ry : Float
}

priv struct BenchSceneState {
  canvas : @render.Canvas
  vp : @render.Viewport
  scene : Scene
}

priv struct BenchFillState {
  canvas : @render.Canvas
  opts : ImageMeshOpts
}

priv struct BenchCssState {
  canvas : @render.Canvas
  vp : @render.Viewport
  image : @render.Image
  transform : Mat4
  x : Float
  y : Float
  w : Float
  h : Float
  perspective : Float
  pox : Float
  poy : Float
}

/// 基准用例数量。
pub fn bench_case_count() -> Int {
  22
}

/// 基准用例名称（索引 0..bench_case_count()-1）。
pub fn bench_case_name(case : Int) -> String {
  match case {
    0 => "tilt_card 800x600 (cached surface)"
    1 => "tilt_card 800x600 (surface rebuilt/frame)"
    2 => "image_mesh 640x360 32x24 lit+bilinear"
    3 => "image_mesh 800x600 32x24 lit+bilinear"
    4 => "image_mesh 800x600 64x48 lit+bilinear"
    5 => "image_mesh 800x600 96x72 lit+bilinear"
    6 => "image_mesh 1280x720 32x24 lit+bilinear"
    7 => "image_mesh 1280x720 64x48 lit+bilinear"
    8 => "image_mesh 1280x720 96x72 lit+bilinear"
    9 => "image_mesh 800x600 64x48 unlit+bilinear"
    10 => "image_mesh 800x600 64x48 lit+nearest"
    11 => "image_mesh 800x600 64x48 lit+wireframe"
    12 => "cube 640x360 (6 faces, lit, cull)"
    13 => "cube 800x600 (6 faces, lit, cull)"
    14 => "cube 1280x720 (6 faces, lit, cull)"
    15 => "scene 640x360 (sphere+cyl+box+floor)"
    16 => "scene 800x600 (sphere+cyl+box+floor)"
    17 => "scene 1280x720 (sphere+cyl+box+floor)"
    18 => "fill 1280x720 1x1 unlit bilinear"
    19 => "fill 1280x720 1x1 lit bilinear"
    20 => "css_layer 800x600 rotateY 24 (affine-ish)"
    21 => "css_layer 800x600 rotateY 64 (strong perspective)"
    _ => "unknown"
  }
}

/// 内部：构造图片网格基准参数。
fn mesh_opts(
  w : Int,
  h : Int,
  gx : Int,
  gy : Int,
  img : @render.Image,
  lit : Bool,
  filter : @render.Filter,
  wire : Bool,
) -> ImageMeshOpts {
  let vp = @render.Viewport::full(w, h)
  let o = ImageMeshOpts::new(vp)
  o.image = Some(img)
  o.grid_x = gx
  o.grid_y = gy
  o.rotate_x = -10.0
  o.rotate_y = -3.0
  o.wave_amp = 0.16
  o.wave_freq = 2.4
  o.wave_phase = 0.7
  o.twist = 0.08
  o.lit = lit
  o.wireframe = wire
  o.background = @render.hex(0x0B0E13)
  o.filter = filter
  o
}

/// 内部：构造场景基准（棋盘地板 + 球 + 圆柱 + 盒子 + 轨道相机 + 工作室光）。
fn make_bench_scene(w : Int, h : Int, cube_tex : @render.Image) -> BenchSceneState {
  let canvas = @render.Canvas::new(w, h)
  let vp = @render.Viewport::full(w, h)
  let cam = Camera::orbit(vec3(0.0, 0.35, 0.0), 5.2, 28.0, 16.0, 38.0)
  let scene = Scene::new(cam)
  scene.background = @render.hex(0x0B0E13)
  let floor_tex = make_checker_image(256, 256, 32, @render.rgb(22, 26, 38), @render.rgb(34, 40, 58))
  let floor_mat = @render.Material::textured(floor_tex, @render.Filter::Bilinear)
  floor_mat.lit = true
  floor_mat.specular = 0.15
  floor_mat.shininess = 18.0
  let _ = scene.add_node(
    Mesh::grid(9.0, 10),
    floor_mat,
    mat4_translate(0.0, -1.0, 0.0),
  )
  let ball_tex = make_demo_art(512, 256, 11)
  let ball_mat = @render.Material::textured(ball_tex, @render.Filter::Bilinear)
  ball_mat.specular = 0.65
  ball_mat.shininess = 48.0
  let _ = scene.add_node(
    Mesh::sphere(1.0, 48, 28),
    ball_mat,
    mat4_mul(mat4_translate(1.15, 0.0, 0.25), mat4_rotate_y(24.0)),
  )
  let cyl_mat = @render.Material::new(@render.rgb(84, 132, 255))
  cyl_mat.specular = 0.5
  cyl_mat.shininess = 36.0
  let _ = scene.add_node(
    Mesh::cylinder(0.58, 1.7, 44),
    cyl_mat,
    mat4_mul(mat4_translate(-1.35, -0.15, -0.15), mat4_rotate_z(8.0)),
  )
  let box_mat = @render.Material::textured(cube_tex, @render.Filter::Bilinear)
  box_mat.specular = 0.4
  box_mat.shininess = 32.0
  let _ = scene.add_node(
    Mesh::box(1.15, 1.15, 1.15),
    box_mat,
    mat4_trs(
      vec3(-0.15, -0.42, 0.95),
      vec3(0.0, 36.0, 0.0),
      vec3(1.0, 1.0, 1.0),
    ),
  )
  scene.use_studio_light()
  { canvas, vp, scene }
}

/// 准备一个基准用例（做资源创建/烘焙；不计入帧耗时）。`case` 越界时回退到 0。
pub fn bench_prepare(case : Int) -> BenchRunner {
  let c = if case < 0 || case >= bench_case_count() { 0 } else { case }
  let name = bench_case_name(c)
  match c {
    0 => {
      let canvas = @render.Canvas::new(800, 600)
      let vp = @render.Viewport::full(800, 600)
      let img = make_demo_art(720, 440, 7)
      let o = TiltCardOpts::new(vp)
      o.image = Some(img)
      o.background = @render.hex(0x0B0E13)
      o.surface = Some(make_card_surface(o))
      o.layers = 2
      {
        name,
        width: 800,
        height: 600,
        tris: 6,
        state: Tilt({ canvas, opts: o, base_ry: 18.0, base_rx: -8.0 }),
      }
    }
    1 => {
      let canvas = @render.Canvas::new(800, 600)
      let vp = @render.Viewport::full(800, 600)
      let img = make_demo_art(720, 440, 7)
      let o = TiltCardOpts::new(vp)
      o.image = Some(img)
      o.background = @render.hex(0x0B0E13)
      o.layers = 2
      {
        name,
        width: 800,
        height: 600,
        tris: 6,
        state: TiltRebuild({ canvas, opts: o, base_ry: 18.0 }),
      }
    }
    2 => {
      let w = 640
      let h = 360
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 32, 24, img, true, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 32 * 24,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    3 => {
      let w = 800
      let h = 600
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 32, 24, img, true, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 32 * 24,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    4 => {
      let w = 800
      let h = 600
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 64, 48, img, true, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 64 * 48,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    5 => {
      let w = 800
      let h = 600
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 96, 72, img, true, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 96 * 72,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    6 => {
      let w = 1280
      let h = 720
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 32, 24, img, true, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 32 * 24,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    7 => {
      let w = 1280
      let h = 720
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 64, 48, img, true, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 64 * 48,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    8 => {
      let w = 1280
      let h = 720
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 96, 72, img, true, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 96 * 72,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    9 => {
      let w = 800
      let h = 600
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 64, 48, img, false, @render.Filter::Bilinear, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 64 * 48,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    10 => {
      let w = 800
      let h = 600
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 64, 48, img, true, @render.Filter::Nearest, false)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 64 * 48,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    11 => {
      let w = 800
      let h = 600
      let img = make_demo_art(640, 420, 3)
      let o = mesh_opts(w, h, 64, 48, img, true, @render.Filter::Bilinear, true)
      {
        name,
        width: w,
        height: h,
        tris: 2 * 64 * 48,
        state: Mesh({ canvas: @render.Canvas::new(w, h), opts: o, base_phase: 0.7 }),
      }
    }
    _ => prepare_tail(c, name)
  }
}

/// 内部：12..21 号用例。
fn prepare_tail(c : Int, name : String) -> BenchRunner {
  match c {
    12 => {
      let w = 640
      let h = 360
      prepare_cube(name, w, h)
    }
    13 => prepare_cube(name, 800, 600)
    14 => prepare_cube(name, 1280, 720)
    15 => {
      let w = 640
      let h = 360
      let cube_tex = make_demo_art(384, 384, 5)
      {
        name,
        width: w,
        height: h,
        tris: 3077,
        state: Scene(make_bench_scene(w, h, cube_tex)),
      }
    }
    16 => {
      let cube_tex = make_demo_art(384, 384, 5)
      {
        name,
        width: 800,
        height: 600,
        tris: 3077,
        state: Scene(make_bench_scene(800, 600, cube_tex)),
      }
    }
    17 => {
      let cube_tex = make_demo_art(384, 384, 5)
      {
        name,
        width: 1280,
        height: 720,
        tris: 3077,
        state: Scene(make_bench_scene(1280, 720, cube_tex)),
      }
    }
    18 => {
      let w = 1280
      let h = 720
      let img = make_demo_art(1280, 720, 9)
      let o = mesh_opts(w, h, 1, 1, img, false, @render.Filter::Bilinear, false)
      o.rotate_x = 0.0
      o.rotate_y = 0.0
      o.wave_amp = 0.0
      o.twist = 0.0
      o.wireframe = false
      {
        name,
        width: w,
        height: h,
        tris: 2,
        state: Fill({ canvas: @render.Canvas::new(w, h), opts: o }),
      }
    }
    19 => {
      let w = 1280
      let h = 720
      let img = make_demo_art(1280, 720, 9)
      let o = mesh_opts(w, h, 1, 1, img, true, @render.Filter::Bilinear, false)
      o.rotate_x = 0.0
      o.rotate_y = 0.0
      o.wave_amp = 0.0
      o.twist = 0.0
      o.wireframe = false
      {
        name,
        width: w,
        height: h,
        tris: 2,
        state: Fill({ canvas: @render.Canvas::new(w, h), opts: o }),
      }
    }
    20 => prepare_css(name, 24.0)
    _ => prepare_css(name, 64.0)
  }
}

fn prepare_cube(name : String, w : Int, h : Int) -> BenchRunner {
  let vp = @render.Viewport::full(w, h)
  let o = CubeOpts::new(vp)
  let faces : Array[@render.Image] = []
  let mut i = 0
  while i < 6 {
    faces.push(make_demo_art(384, 384, i * 13 + 5))
    i += 1
  }
  o.faces = faces
  o.background = @render.hex(0x0B0E13)
  o.lit = true
  o.cull = true
  o.wireframe = false
  {
    name,
    width: w,
    height: h,
    tris: 12,
    state: Cube({ canvas: @render.Canvas::new(w, h), opts: o, base_ry: -32.0 }),
  }
}

fn prepare_css(name : String, angle : Float) -> BenchRunner {
  let w = 800
  let h = 600
  let vp = @render.Viewport::full(w, h)
  let image = make_demo_art(480, 300, 17)
  let transform = mat4_mul(mat4_rotate_y(angle), mat4_rotate_x(-10.0))
  {
    name,
    width: w,
    height: h,
    tris: 2,
    state: Css({
      canvas: @render.Canvas::new(w, h),
      vp,
      image,
      transform,
      x: 120.0,
      y: 130.0,
      w: 560.0,
      h: 350.0,
      perspective: 900.0,
      pox: 400.0,
      poy: 300.0,
    }),
  }
}

/// 渲染基准的第 `frame` 帧（`frame` 从 0 开始；驱动动画相位/旋转）。返回该帧统计。
pub fn bench_frame(runner : BenchRunner, frame : Int) -> RenderStats {
  let f = Float::from_int(frame)
  match runner.state {
    Tilt(st) => {
      let o = st.opts
      o.rotate_y = st.base_ry + 18.0 * @math.sinf(f * 0.35)
      o.rotate_x = st.base_rx + 4.0 * @math.cosf(f * 0.27)
      render_tilt_card(st.canvas, o)
    }
    TiltRebuild(st) => {
      let o = st.opts
      o.rotate_y = st.base_ry + 18.0 * @math.sinf(f * 0.35)
      o.surface = None
      render_tilt_card(st.canvas, o)
    }
    Mesh(st) => {
      let o = st.opts
      o.wave_phase = st.base_phase + f * 0.35
      o.rotate_y = -3.0 + 6.0 * @math.sinf(f * 0.2)
      render_image_mesh(st.canvas, o)
    }
    Cube(st) => {
      let o = st.opts
      o.rotate_y = st.base_ry + 14.0 * @math.sinf(f * 0.3)
      render_cube(st.canvas, o)
    }
    Scene(st) => {
      st.scene.camera = Camera::orbit(vec3(0.0, 0.35, 0.0), 5.2, 28.0 + 12.0 * @math.sinf(f * 0.25), 16.0, 38.0)
      render_scene(st.canvas, st.scene, st.vp)
    }
    Fill(st) => render_image_mesh(st.canvas, st.opts)
    Css(st) => {
      let tr = mat4_mul(mat4_rotate_y(6.0 * @math.sinf(f * 0.3)), st.transform)
      render_css_image_layer(
        st.canvas,
        st.image,
        st.vp,
        st.x,
        st.y,
        st.w,
        st.h,
        tr,
        st.perspective,
        st.pox,
        st.poy,
        280.0,
        175.0,
      )
    }
  }
}
