// hn/engine/scene/samples — 生成伪 3D 样张（PPM）到 spikes/3d/out/。
//
// 运行（从 engine/ 目录）：
//   moon run --target native --release scene/samples
// 或直接：bash ../spikes/3d/run_samples.sh（见 spikes/3d/README.md）
//
// 资产：优先读 demos/pseudo3d/assets/{card,mesh,cube}.ppm（真实纹理）；缺失时退回程序生成纹理。
// 输出：../spikes/3d/out/{tilt_card,image_mesh,image_mesh_wire,cube,scene_showcase}.ppm

/// 读取 PPM 资产；失败则用程序生成纹理兜底。
fn load_asset(path : String, fw : Int, fh : Int, seed : Int) -> @render.Image {
  let bytes = read_file(path)
  if bytes.length() > 20 {
    match @render.Image::from_ppm(bytes) {
      Some(img) => return img
      None => ()
    }
  }
  @scene.make_demo_art(fw, fh, seed)
}

/// 深色氛围背景：渐变 + 柔光 + 细网格 + 地平线光带。
fn paint_backdrop(c : @render.Canvas, w : Int, h : Int, hue : Float) -> Unit {
  let wf = Float::from_int(w)
  let hf = Float::from_int(h)
  let top = @scene.hsl_color(hue, 0.42, 0.07)
  let mid = @scene.hsl_color(hue + 16.0, 0.5, 0.13)
  let bot = @scene.hsl_color(hue + 36.0, 0.55, 0.08)
  c.fill_linear_gradient(0, 0, w, h, top, mid, 170.0)
  let mid_y = (hf * 0.58).to_int()
  c.fill_linear_gradient(0, mid_y, w, h - mid_y, @render.transparent(), bot, 180.0)
  // 柔光斑
  c.fill_soft_round_rect(
    wf * 0.5 - wf * 0.42,
    hf * 0.12,
    wf * 0.84,
    hf * 0.72,
    160.0,
    @scene.hsl_color(hue + 30.0, 0.75, 0.55).with_alpha(24),
    150.0,
  )
  c.fill_circle(wf * 0.82, hf * 0.2, wf * 0.16, @scene.hsl_color(hue + 20.0, 0.8, 0.6).with_alpha(18))
  // 细网格
  let step = (wf / 16.0).max(28.0)
  let mut x = step * 0.5
  while x < wf {
    c.draw_line(x, 0.0, x, hf, @render.rgba(255, 255, 255, 9))
    x += step
  }
  let mut y = step * 0.5
  while y < hf {
    c.draw_line(0.0, y, wf, y, @render.rgba(255, 255, 255, 9))
    y += step
  }
  // 地平线光带
  let hy = hf * 0.72
  c.fill_linear_gradient(
    0,
    (hy - 1.0).to_int(),
    w,
    3,
    @render.rgba(120, 190, 255, 0),
    @render.rgba(120, 190, 255, 70),
    90.0,
  )
  c.fill_linear_gradient(
    0,
    (hy + 1.0).to_int(),
    w,
    2,
    @render.rgba(120, 190, 255, 60),
    @render.rgba(120, 190, 255, 0),
    90.0,
  )
}

fn out_path(name : String) -> String {
  "../spikes/3d/out/" + name
}

fn save(c : @render.Canvas, name : String) -> Unit {
  let ok = write_file(out_path(name), c.to_ppm())
  if ok {
    println("[samples] wrote " + out_path(name))
  } else {
    println("[samples] FAILED to write " + out_path(name))
  }
}

/// 样张 1：倾斜图片卡（透视 + 圆角 + 边框 + 高光 + 柔和阴影 + 叠层）。
fn sample_tilt_card(card_img : @render.Image) -> Unit {
  let w = 960
  let h = 640
  let c = @render.Canvas::new(w, h)
  paint_backdrop(c, w, h, 222.0)
  let o = @scene.TiltCardOpts::new(@render.Viewport::full(w, h))
  o.image = Some(card_img)
  o.rotate_x = -9.0
  o.rotate_y = 20.0
  o.rotate_z = -1.5
  o.layers = 2
  o.shadow_alpha = 0.62
  o.shadow_blur = 46.0
  o.shine = 0.5
  o.background = @render.transparent()
  // 预烘焙卡面（动画场景同样先缓存 surface 再逐帧改角度）
  o.surface = Some(@scene.make_card_surface(o))
  let st = @scene.render_tilt_card(c, o)
  println(
    "[tilt_card] tris=" +
    st.tris_submitted.to_string() +
    " shaded=" +
    st.pixels_shaded.to_string(),
  )
  save(c, "tilt_card.ppm")
}

/// 样张 2：图片细分网格波浪（真实图片 + 光照 + 透视）。
fn sample_image_mesh(mesh_img : @render.Image) -> Unit {
  let w = 960
  let h = 640
  let c = @render.Canvas::new(w, h)
  paint_backdrop(c, w, h, 205.0)
  let o = @scene.ImageMeshOpts::new(@render.Viewport::full(w, h))
  o.image = Some(mesh_img)
  o.grid_x = 64
  o.grid_y = 44
  o.rotate_x = -12.0
  o.rotate_y = -4.0
  o.wave_amp = 0.17
  o.wave_freq = 2.3
  o.wave_phase = 1.1
  o.twist = 0.10
  o.lit = true
  let st = @scene.render_image_mesh(c, o)
  println(
    "[image_mesh] tris=" +
    st.tris_submitted.to_string() +
    " shaded=" +
    st.pixels_shaded.to_string(),
  )
  save(c, "image_mesh.ppm")
}

/// 样张 3：图片网格 + 线框叠加（展示三角网格密度与波浪形变）。
fn sample_image_mesh_wire(mesh_img : @render.Image) -> Unit {
  let w = 960
  let h = 640
  let c = @render.Canvas::new(w, h)
  paint_backdrop(c, w, h, 262.0)
  let o = @scene.ImageMeshOpts::new(@render.Viewport::full(w, h))
  o.image = Some(mesh_img)
  o.grid_x = 40
  o.grid_y = 28
  o.rotate_x = -16.0
  o.rotate_y = 6.0
  o.wave_amp = 0.22
  o.wave_freq = 1.9
  o.wave_phase = 0.4
  o.twist = 0.16
  o.lit = true
  o.wireframe = true
  o.wire_color = @render.rgba(190, 240, 255, 130)
  let st = @scene.render_image_mesh(c, o)
  println(
    "[image_mesh_wire] tris=" + st.tris_submitted.to_string(),
  )
  save(c, "image_mesh_wire.ppm")
}

/// 样张 4：立方体六面贴图（真实 cube 资产贴 6 面 + 光照 + 地面柔影）。
fn sample_cube(cube_img : @render.Image) -> Unit {
  let w = 900
  let h = 640
  let c = @render.Canvas::new(w, h)
  paint_backdrop(c, w, h, 232.0)
  // 地面柔影（2D 椭圆感阴影）
  let wf = Float::from_int(w)
  let hf = Float::from_int(h)
  c.fill_soft_round_rect(
    wf * 0.5 - 210.0,
    hf * 0.5 + 138.0,
    420.0,
    96.0,
    48.0,
    @render.rgb(0, 0, 0).with_alpha(150),
    52.0,
  )
  let o = @scene.CubeOpts::new(@render.Viewport::full(w, h))
  let faces : Array[@render.Image] = []
  let mut i = 0
  while i < 6 {
    faces.push(cube_img)
    i += 1
  }
  o.faces = faces
  o.rotate_x = -22.0
  o.rotate_y = -34.0
  o.rotate_z = 3.0
  o.perspective = 4.2
  o.lit = true
  let st = @scene.render_cube(c, o)
  println(
    "[cube] tris=" +
    st.tris_submitted.to_string() +
    " culled=" +
    st.tris_culled.to_string() +
    " shaded=" +
    st.pixels_shaded.to_string(),
  )
  save(c, "cube.ppm")
}

/// 样张 5：Scene 场景图（网格地板 + 球体 + 圆柱 + 立方体 + 轨道相机 + 工作室光）。
fn sample_scene(cube_img : @render.Image) -> Unit {
  let w = 960
  let h = 640
  let c = @render.Canvas::new(w, h)
  paint_backdrop(c, w, h, 212.0)
  let cam = @scene.Camera::orbit(
    @scene.vec3(0.0, 0.35, 0.0),
    5.2,
    28.0,
    16.0,
    38.0,
  )
  let scene = @scene.Scene::new(cam)
  scene.background = @render.transparent()
  // 棋盘格地板
  let floor_tex = @scene.make_checker_image(256, 256, 32, @render.rgb(22, 26, 38), @render.rgb(34, 40, 58))
  let floor_mat = @render.Material::textured(floor_tex, @render.Filter::Bilinear)
  floor_mat.lit = true
  floor_mat.specular = 0.15
  floor_mat.shininess = 18.0
  floor_mat.texture = Some(floor_tex)
  let _ = scene.add_node(
    @scene.Mesh::grid(9.0, 10),
    floor_mat,
    @scene.mat4_translate(0.0, -1.0, 0.0),
  )
  // 球体（程序纹理 + 高光）
  let ball_tex = @scene.make_demo_art(512, 256, 11)
  let ball_mat = @render.Material::textured(ball_tex, @render.Filter::Bilinear)
  ball_mat.specular = 0.65
  ball_mat.shininess = 48.0
  let _ = scene.add_node(
    @scene.Mesh::sphere(1.0, 48, 28),
    ball_mat,
    @scene.mat4_mul(
      @scene.mat4_translate(1.15, 0.0, 0.25),
      @scene.mat4_rotate_y(24.0),
    ),
  )
  // 圆柱
  let cyl_mat = @render.Material::new(@render.rgb(84, 132, 255))
  cyl_mat.specular = 0.5
  cyl_mat.shininess = 36.0
  let _ = scene.add_node(
    @scene.Mesh::cylinder(0.58, 1.7, 44),
    cyl_mat,
    @scene.mat4_mul(
      @scene.mat4_translate(-1.35, -0.15, -0.15),
      @scene.mat4_rotate_z(8.0),
    ),
  )
  // 立方体（真实贴图资产）
  let box_tex = cube_img
  let box_mat = @render.Material::textured(box_tex, @render.Filter::Bilinear)
  box_mat.specular = 0.4
  box_mat.shininess = 32.0
  let _ = scene.add_node(
    @scene.Mesh::box(1.15, 1.15, 1.15),
    box_mat,
    @scene.mat4_trs(
      @scene.vec3(-0.15, -0.42, 0.95),
      @scene.vec3(0.0, 36.0, 0.0),
      @scene.vec3(1.0, 1.0, 1.0),
    ),
  )
  scene.use_studio_light()
  let st = @scene.render_scene(c, scene, @render.Viewport::full(w, h))
  println(
    "[scene] tris=" +
    st.tris_submitted.to_string() +
    " culled=" +
    st.tris_culled.to_string() +
    " shaded=" +
    st.pixels_shaded.to_string(),
  )
  save(c, "scene_showcase.ppm")
}

fn main {
  let card_img = load_asset("../demos/pseudo3d/assets/card.ppm", 720, 440, 7)
  let mesh_img = load_asset("../demos/pseudo3d/assets/mesh.ppm", 640, 420, 3)
  let cube_img = load_asset("../demos/pseudo3d/assets/cube.ppm", 512, 512, 5)
  println(
    "[samples] assets: card=" +
    card_img.width.to_string() +
    "x" +
    card_img.height.to_string() +
    " mesh=" +
    mesh_img.width.to_string() +
    "x" +
    mesh_img.height.to_string() +
    " cube=" +
    cube_img.width.to_string() +
    "x" +
    cube_img.height.to_string(),
  )
  sample_tilt_card(card_img)
  sample_image_mesh(mesh_img)
  sample_image_mesh_wire(mesh_img)
  sample_cube(cube_img)
  sample_scene(cube_img)
}
