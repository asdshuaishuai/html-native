// hn/engine/scene — 伪 3D 组件渲染函数（纯 MoonBit 软光栅；不依赖 HTML/CSS parser）。
//
// 三个可直接被 `<hn-scene>` / `<hn-mesh>` / `<img class="tilt">` / CSS 3D 驱动的组件：
//   - render_tilt_card：透视图片卡（圆角/边框/高光/柔和阴影/背后堆叠层），可设倾斜角
//   - render_image_mesh：图片细分网格（波浪/鞍形扭曲/倾斜/透视/可选光照与线框）
//   - render_cube：立方体六面贴图（可选光照/背面剔除/线框）
//
// 约定：
// - 组件渲染到 `vp`（画布内矩形），只影响该区域（内部 push_clip）；背景 alpha=0 时保留已有像素
//   （便于先画 2D 背景或与页面合成）。
// - 旋转字段 rotate_x/rotate_y/rotate_z 采用 CSS 视觉约定：
//   rotate_x 正值 = 顶边远离观察者；rotate_y 正值 = 右边远离观察者；rotate_z 正值 = 屏幕顺时针。
// - 伪 3D 投影 = 针孔相机（相机在 z=perspective，看向 -Z）：screen = center + P * d/(d - z)。
//   card 以像素为世界单位；mesh/cube 以归一化世界单位（1 unit = 边长 2 的立方体半边长）。
// - 透明/混合：卡片圆角边缘 alpha 混合；层间用 z-buffer 深度测试 + 先画远层。
// - 动画：调用方每帧改 rotate_* / wave_phase 等字段再调用即可（无隐藏状态）。

/// 内部：Int → Float。
fn ff(v : Int) -> Float {
  Float::from_int(v)
}

/// 内部：伪 3D 相机（cx,cy 为组件中心；d 为相机距离；near/far 为深度映射范围）。
priv struct PseudoCam {
  cx : Float
  cy : Float
  d : Float
  near : Float
  far : Float
}

/// 内部：CSS 视觉约定的倾斜矩阵 `Ry(ry) * Rx(-rx) * Rz(-rz)`（世界 y 向上）。
fn tilt_matrix(rx : Float, ry : Float, rz : Float) -> Mat4 {
  mat4_mul(
    mat4_rotate_y(ry),
    mat4_mul(mat4_rotate_x(-rx), mat4_rotate_z(-rz)),
  )
}

/// 内部：透视投影一个世界点（世界单位为像素或归一化单位）到 RasterVertex。
fn pseudo_vertex(
  cam : PseudoCam,
  wx : Float,
  wy : Float,
  wz : Float,
  nx : Float,
  ny : Float,
  nz : Float,
  u : Float,
  v : Float,
) -> @render.RasterVertex {
  let w = cam.d - wz
  let iw : Float = if w.abs() > 0.000001 { 1.0 / w } else { 0.000001 }
  let f = cam.d * iw
  // NDC z（0 近 / 1 远）：相机 z=0 看 -Z，近平面 w=near、远平面 w=far
  let a = cam.far / (cam.near - cam.far)
  let b = cam.far * cam.near / (cam.near - cam.far)
  let z_view = wz - cam.d
  let ndc_z = (a * z_view + b) * iw
  let rv = @render.RasterVertex::new()
  rv.x = cam.cx + wx * f
  rv.y = cam.cy - wy * f
  rv.z = ndc_z
  rv.inv_w = iw
  rv.u = u
  rv.v = v
  rv.nx = nx
  rv.ny = ny
  rv.nz = nz
  rv.wx = wx
  rv.wy = wy
  rv.wz = wz
  rv
}

/// 内部：由光栅器统计构造 RenderStats。
fn stats_of(rz : @render.Rasterizer) -> RenderStats {
  {
    tris_submitted: rz.tris_submitted,
    tris_culled: rz.tris_culled,
    tris_rasterized: rz.tris_rasterized,
    pixels_shaded: rz.pixels_shaded,
    pixels_covered: rz.pixels_covered,
    pixels_blended: rz.pixels_blended,
  }
}

// ============================================================================
// 1) render_tilt_card — 透视图片卡
// ============================================================================

/// 透视图片卡参数。用 `TiltCardOpts::new(vp)` 取得默认值后按需改字段。
pub(all) struct TiltCardOpts {
  mut vp : @render.Viewport
  /// 卡面图片；None 时用程序生成的抽象图（`make_demo_art`）。
  mut image : @render.Image?
  /// 预烘焙卡面 RGBA（含圆角/边框/高光）；设置后跳过每帧重建（动画场景建议缓存）。
  mut surface : @render.Image?
  /// 倾斜角（度，CSS 视觉约定：rotate_x 正值顶边后仰；rotate_y 正值右边后仰；rotate_z 顺时针）。
  mut rotate_x : Float
  mut rotate_y : Float
  mut rotate_z : Float
  /// 相机距离（像素；越大透视越弱）。默认 1100。
  mut perspective : Float
  /// 圆角半径（像素；0 = 自动 ≈ 短边 5.5%）。
  mut corner_radius : Float
  /// 边框宽度 / 颜色（像素；0 = 无边框）。
  mut border_width : Float
  mut border_color : @render.Color
  /// 高光强度 0..1（斜向光泽 + 顶部柔光）。
  mut shine : Float
  /// 柔和阴影：峰值 alpha 0..1、模糊半径/偏移（像素）。
  mut shadow_alpha : Float
  mut shadow_blur : Float
  mut shadow_dx : Float
  mut shadow_dy : Float
  /// 背后堆叠层数（0..3）；每层沿本地 +X/-Y/-Z 偏移，形成卡片厚度/叠层感。
  mut layers : Int
  /// 组件区域背景（alpha=0 表示不清理，透出已有像素）。
  mut background : @render.Color
}

/// 图片卡默认参数（rotate_y=18, rotate_x=-8, 2 层叠层，柔和阴影，高光 0.45）。
pub fn TiltCardOpts::new(vp : @render.Viewport) -> TiltCardOpts {
  {
    vp,
    image: None,
    surface: None,
    rotate_x: -8.0,
    rotate_y: 18.0,
    rotate_z: 0.0,
    perspective: 1100.0,
    corner_radius: 0.0,
    border_width: 1.6,
    border_color: @render.rgba(255, 255, 255, 70),
    shine: 0.45,
    shadow_alpha: 0.55,
    shadow_blur: 42.0,
    shadow_dx: 12.0,
    shadow_dy: 26.0,
    layers: 2,
    background: @render.transparent(),
  }
}

/// 内部：卡片在组件内的世界尺寸（像素；按 0.84 区域适配，保持图片宽高比）。
fn card_fit(vp : @render.Viewport, aspect : Float) -> (Float, Float) {
  let max_w = ff(vp.w) * 0.84
  let max_h = ff(vp.h) * 0.84
  let a = if aspect > 0.01 { aspect } else { 1.6 }
  let mut cw = max_w
  let mut ch = cw / a
  if ch > max_h {
    ch = max_h
    cw = ch * a
  }
  (cw, ch)
}

/// 内部：把图片（含圆角/边框/斜向高光）烘焙成卡面 RGBA 纹理（非预乘；圆角外 alpha=0）。
/// `tw/th` 为纹理像素尺寸；`radius/border_w` 以纹理像素为单位。
fn bake_card_surface(
  image : @render.Image,
  tw : Int,
  th : Int,
  radius : Float,
  border_w : Float,
  border_color : @render.Color,
  shine : Float,
) -> @render.Image {
  let wf = ff(tw)
  let hf = ff(th)
  let iw = ff(image.width)
  let ih = ff(image.height)
  let target = wf / hf
  let ratio = iw / ih
  let mut sw = iw
  let mut sh = ih
  if ratio > target {
    sw = ih * target
  } else {
    sh = iw / target
  }
  let sx0 = (iw - sw) * 0.5
  let sy0 = (ih - sh) * 0.5
  let out = @render.Image::new(tw, th, @render.transparent())
  let px = out.pixels
  let cx = wf * 0.5
  let cy = hf * 0.5
  let bw = border_w.max(0.0)
  let ba = ff(border_color.a) / 255.0
  let mut y = 0
  while y < th {
    let v = (ff(y) + 0.5) / hf
    let sv = (sy0 + v * sh) / ih
    let mut x = 0
    while x < tw {
      let u = (ff(x) + 0.5) / wf
      let su = (sx0 + u * sw) / iw
      let c = image.sample_bilinear(su, sv)
      // 基础亮度：上亮下暗，轻微层次
      let shade : Float = 1.06 - 0.20 * v
      let mut r = ff(c.r) * shade
      let mut g = ff(c.g) * shade
      let mut b = ff(c.b) * shade
      // 斜向高光带 + 顶部柔光
      let diag = u * 0.85 + v * 0.65
      let band : Float = ((1.0 : Float) - ((diag - 0.32).abs() / 0.34)).clamp(min=0.0, max=1.0)
      let gloss : Float = shine * (band * band * 0.42 + (0.10 : Float) * ((1.0 : Float) - v) * ((1.0 : Float) - v))
      r += gloss * 255.0
      g += gloss * 255.0
      b += gloss * 255.0
      // 圆角 SDF：覆盖率 + 边框
      let d = @render.sdf_round_rect(ff(x) + 0.5, ff(y) + 0.5, cx, cy, cx, cy, radius)
      if bw > 0.0 && ba > 0.0 {
        let bfac = ((d + bw) / (bw * 0.8 + 0.001)).clamp(min=0.0, max=1.0)
        let m = bfac * ba
        r = r + (ff(border_color.r) - r) * m
        g = g + (ff(border_color.g) - g) * m
        b = b + (ff(border_color.b) - b) * m
      }
      let cov = ((0.5 : Float) - d).clamp(min=0.0, max=1.0)
      let o = (y * tw + x) * 4
      px[o] = @render.clamp_u8(r).to_byte()
      px[o + 1] = @render.clamp_u8(g).to_byte()
      px[o + 2] = @render.clamp_u8(b).to_byte()
      px[o + 3] = @render.clamp_u8(cov * 255.0).to_byte()
      x += 1
    }
    y += 1
  }
  out
}

/// 烘焙卡面纹理（可缓存复用；动画场景先调用一次，再把结果写入 `opts.surface`）。
/// 图片/圆角/边框/高光变化时需重新烘焙；仅倾斜/阴影/层数变化不需要。
pub fn make_card_surface(opts : TiltCardOpts) -> @render.Image {
  let img = match opts.image {
    Some(i) => i
    None => make_demo_art(640, 400, 7)
  }
  let aspect = if img.width > 0 && img.height > 0 {
    ff(img.width) / ff(img.height)
  } else {
    1.6
  }
  let (cw, ch) = card_fit(opts.vp, aspect)
  let long = cw.max(ch)
  let scale : Float = if long > 900.0 { 900.0 / long } else { 1.0 }
  let tw = (cw * scale).round().to_int().max(8)
  let th = (ch * scale).round().to_int().max(8)
  let radius_world = if opts.corner_radius > 0.0 {
    opts.corner_radius
  } else {
    cw.min(ch) * 0.055
  }
  bake_card_surface(
    img,
    tw,
    th,
    radius_world * scale,
    opts.border_width * scale,
    opts.border_color,
    opts.shine,
  )
}

/// 内部：卡片投影一个本地点（世界 = R * local）。
fn card_project(cam : PseudoCam, r : Mat4, x : Float, y : Float, z : Float) -> @render.RasterVertex {
  let w = r.transform_point({ x, y, z })
  pseudo_vertex(cam, w.x, w.y, w.z, 0.0, 0.0, 1.0, 0.0, 0.0)
}

/// 渲染透视图片卡（圆角/边框/高光/阴影/叠层/可选倾斜）。只影响 `opts.vp` 区域。
pub fn render_tilt_card(canvas : @render.Canvas, opts : TiltCardOpts) -> RenderStats {
  let vp = opts.vp
  let empty = {
    tris_submitted: 0,
    tris_culled: 0,
    tris_rasterized: 0,
    pixels_shaded: 0,
    pixels_covered: 0,
    pixels_blended: 0,
  }
  if vp.w <= 0 || vp.h <= 0 {
    return empty
  }
  let surf = match opts.surface {
    Some(s) => s
    None => make_card_surface(opts)
  }
  let aspect = if surf.width > 0 && surf.height > 0 {
    ff(surf.width) / ff(surf.height)
  } else {
    1.6
  }
  let (cw, ch) = card_fit(vp, aspect)
  let d = opts.perspective.max(200.0)
  let cam : PseudoCam = {
    cx: ff(vp.w) * 0.5,
    cy: ff(vp.h) * 0.5,
    d,
    near: 40.0,
    far: 6000.0,
  }
  let r = tilt_matrix(opts.rotate_x, opts.rotate_y, opts.rotate_z)
  canvas.push_clip(vp.x, vp.y, vp.w, vp.h)
  if opts.background.a > 0 {
    canvas.clear_rect(vp.x, vp.y, vp.w, vp.h, opts.background)
  }
  // 1) 2D 柔和阴影：按卡片 4 角投影包围盒 + 偏移
  if opts.shadow_alpha > 0.0 {
    let mut minx : Float = 1.0e9
    let mut maxx : Float = -1.0e9
    let mut miny : Float = 1.0e9
    let mut maxy : Float = -1.0e9
    let xs : Array[Float] = [-cw * 0.5, cw * 0.5, cw * 0.5, -cw * 0.5]
    let ys : Array[Float] = [-ch * 0.5, -ch * 0.5, ch * 0.5, ch * 0.5]
    let mut i = 0
    while i < 4 {
      let q = card_project(cam, r, xs[i], ys[i], 0.0)
      minx = minx.min(q.x)
      maxx = maxx.max(q.x)
      miny = miny.min(q.y)
      maxy = maxy.max(q.y)
      i += 1
    }
    let gx = ff(vp.x)
    let gy = ff(vp.y)
    let sw = (maxx - minx) * 0.96
    let sh = (maxy - miny) * 0.96
    let scx = gx + (minx + maxx) * 0.5 + opts.shadow_dx
    let scy = gy + (miny + maxy) * 0.5 + opts.shadow_dy
    let sr = if opts.corner_radius > 0.0 {
      opts.corner_radius
    } else {
      cw.min(ch) * 0.055
    }
    canvas.fill_soft_round_rect(
      scx - sw * 0.5,
      scy - sh * 0.5,
      sw,
      sh,
      sr,
      @render.rgb(0, 0, 0).with_alpha(@render.clamp_u8(opts.shadow_alpha * 255.0)),
      opts.shadow_blur,
    )
  }
  // 2) 3D 卡片：先画远层（本地 -Z / 右下偏移），再画正面
  let rz = @render.Rasterizer::new(canvas, vp)
  rz.cull = false
  rz.wireframe = false
  let layers = opts.layers.clamp(min=0, max=3)
  // 先画正面（写入 z-buffer），再画背后层：被正面遮住的像素在深度测试处直接丢弃，
  // 只着色露出边缘的少量像素（比先画背层再被正面整片覆盖快 ~2x）。
  let mut li = 0
  while li <= layers {
    let is_front = li == 0
    let ox : Float = if is_front { 0.0 } else { ff(li) * 12.0 }
    let oy : Float = if is_front { 0.0 } else { -ff(li) * 10.0 }
    let oz : Float = if is_front { 0.0 } else { -ff(li) * 30.0 }
    let mat = @render.Material::textured(surf, @render.Filter::Bilinear)
    mat.blend = true
    mat.depth_write = true
    if !is_front {
      let t : Float = ((0.72 : Float) - (0.18 : Float) * ff(li - 1)).clamp(min=0.3, max=0.8)
      mat.color = @render.rgb(
        @render.clamp_u8(255.0 * t * 0.80),
        @render.clamp_u8(255.0 * t * 0.86),
        @render.clamp_u8(255.0 * t),
      )
    }
    let hw = cw * 0.5
    let hh = ch * 0.5
    let bl = card_project(cam, r, -hw + ox, -hh + oy, oz)
    let br = card_project(cam, r, hw + ox, -hh + oy, oz)
    let tr = card_project(cam, r, hw + ox, hh + oy, oz)
    let tl = card_project(cam, r, -hw + ox, hh + oy, oz)
    bl.u = 0.0
    bl.v = 1.0
    br.u = 1.0
    br.v = 1.0
    tr.u = 1.0
    tr.v = 0.0
    tl.u = 0.0
    tl.v = 0.0
    let _ = rz.draw_triangle(bl, br, tr, mat)
    let _ = rz.draw_triangle(bl, tr, tl, mat)
    li += 1
  }
  let st = stats_of(rz)
  canvas.pop_clip()
  st
}

// ============================================================================
// 2) render_image_mesh — 图片细分网格（波浪 / 鞍形扭曲 / 倾斜 / 透视）
// ============================================================================

/// 图片网格参数。用 `ImageMeshOpts::new(vp)` 取得默认值后按需改字段。
pub(all) struct ImageMeshOpts {
  mut vp : @render.Viewport
  /// 贴图；None 时用程序生成抽象图。
  mut image : @render.Image?
  /// 组件背景（alpha=0 表示不清理）。
  mut background : @render.Color
  /// 细分密度（网格段数）；三角形数 = 2 * grid_x * grid_y。
  mut grid_x : Int
  mut grid_y : Int
  /// 倾斜角（度，CSS 视觉约定；rotate_x 正值顶边后仰）。
  mut rotate_x : Float
  mut rotate_y : Float
  mut rotate_z : Float
  /// 相机距离（归一化世界单位，图像半宽=1；越大透视越弱）。默认 3.2。
  mut perspective : Float
  /// 波浪振幅（归一化世界单位；0.16 约等于半宽的 16%）。
  mut wave_amp : Float
  /// 波浪空间频率（默认 2.4）。
  mut wave_freq : Float
  /// 波浪相位（弧度；动画每帧推进）。
  mut wave_phase : Float
  /// 鞍形扭曲强度（z += twist * (u-0.5)*(v-0.5)*4）。
  mut twist : Float
  /// 纹理采样过滤（默认双线性；Nearest 更快但锯齿）。
  mut filter : @render.Filter
  /// 是否启用 Lambert + Blinn-Phong 光照（默认开）。
  mut lit : Bool
  mut lighting : @render.Lighting
  /// 线框叠加。
  mut wireframe : Bool
  mut wire_color : @render.Color
}

/// 图片网格默认参数（48×32 网格、轻倾斜、波浪 0.16、光照开）。
pub fn ImageMeshOpts::new(vp : @render.Viewport) -> ImageMeshOpts {
  {
    vp,
    image: None,
    background: @render.transparent(),
    grid_x: 48,
    grid_y: 32,
    rotate_x: -8.0,
    rotate_y: 0.0,
    rotate_z: 0.0,
    perspective: 3.2,
    wave_amp: 0.16,
    wave_freq: 2.4,
    wave_phase: 0.0,
    twist: 0.0,
    filter: @render.Filter::Bilinear,
    lit: true,
    lighting: @render.Lighting::default_studio(),
    wireframe: false,
    wire_color: @render.rgba(170, 225, 255, 120),
  }
}

/// 渲染图片细分网格（波浪/扭曲/倾斜/透视 + 纹理 + 可选光照/线框）。只影响 `opts.vp` 区域。
pub fn render_image_mesh(
  canvas : @render.Canvas,
  opts : ImageMeshOpts,
) -> RenderStats {
  let vp = opts.vp
  let empty = {
    tris_submitted: 0,
    tris_culled: 0,
    tris_rasterized: 0,
    pixels_shaded: 0,
    pixels_covered: 0,
    pixels_blended: 0,
  }
  if vp.w <= 0 || vp.h <= 0 {
    return empty
  }
  let img = match opts.image {
    Some(i) => i
    None => make_demo_art(640, 420, 3)
  }
  let iw = ff(img.width)
  let ih = ff(img.height)
  let img_aspect = if iw > 0.0 && ih > 0.0 { ih / iw } else { 0.65 }
  let gx = opts.grid_x.clamp(min=1, max=256)
  let gy = opts.grid_y.clamp(min=1, max=256)
  // 归一化世界：半宽 1，半高 aspect；按视口适配像素缩放 S（z=0 处）
  let s_px : Float = ((0.42 : Float) * ff(vp.w)).min((0.43 : Float) * ff(vp.h) / img_aspect)
  let hw = s_px
  let hh = s_px * img_aspect
  let d_px = opts.perspective.max(1.2) * s_px
  let near = (0.08 : Float) * s_px
  let far = (60.0 : Float) * s_px
  let cam : PseudoCam = {
    cx: ff(vp.w) * 0.5,
    cy: ff(vp.h) * 0.5,
    d: d_px,
    near,
    far,
  }
  let r = tilt_matrix(opts.rotate_x, opts.rotate_y, opts.rotate_z)
  let amp = opts.wave_amp * s_px
  let freq = opts.wave_freq
  let phase = opts.wave_phase
  let twist = opts.twist * s_px
  let tau : Float = 6.283185307179586
  let cols = gx + 1
  let nv = cols * (gy + 1)
  let rvs : FixedArray[@render.RasterVertex] = FixedArray::make(
    nv,
    @render.RasterVertex::new(),
  )
  let mut j = 0
  while j <= gy {
    let v : Float = ff(j) / ff(gy)
    let mut i = 0
    while i <= gx {
      let u : Float = ff(i) / ff(gx)
      let x = (u * 2.0 - 1.0) * hw
      let y = ((0.5 : Float) - v) * 2.0 * hh
      // z(u,v) = amp*(sin(u*2πf+φ)*cos(v*πf*0.62+0.55φ) + 0.35*sin((u+v)*2πf*0.72+1.35φ)) + twist*(u-.5)(v-.5)*4
      let a1 = u * tau * freq + phase
      let a2 = v * 3.141592653589793 * freq * 0.62 + phase * 0.55
      let a3 = (u + v) * tau * freq * 0.72 + phase * 1.35
      let s1 = @math.sinf(a1)
      let c1 = @math.cosf(a1)
      let s2 = @math.sinf(a2)
      let c2 = @math.cosf(a2)
      let s3 = @math.sinf(a3)
      let c3 = @math.cosf(a3)
      let z = amp * (s1 * c2 + (0.35 : Float) * s3) + twist * (u - 0.5) * (v - 0.5) * 4.0
      // 解析偏导 → 法线：N = (-2H dz/du, 2W dz/dv, 4WH)
      let dzdu = amp *
        (tau * freq * c1 * c2 + (0.35 : Float) * tau * freq * 0.72 * c3) +
        twist * 4.0 * (v - 0.5)
      let dzdv = amp *
        (s1 * (-s2) * 3.141592653589793 * freq * 0.62 +
        (0.35 : Float) * c3 * tau * freq * 0.72) +
        twist * 4.0 * (u - 0.5)
      let nlx = (-2.0 : Float) * hh * dzdu
      let nly = (2.0 : Float) * hw * dzdv
      let nlz = (4.0 : Float) * hw * hh
      let nl = (nlx * nlx + nly * nly + nlz * nlz).sqrt()
      let n_inv : Float = if nl > 0.000001 { 1.0 / nl } else { 1.0 }
      // 旋转到世界
      let wp = r.transform_point({ x, y, z })
      let wn = r.transform_dir({ x: nlx * n_inv, y: nly * n_inv, z: nlz * n_inv })
      let rv = pseudo_vertex(cam, wp.x, wp.y, wp.z, wn.x, wn.y, wn.z, u, v)
      rvs[j * cols + i] = rv
      i += 1
    }
    j += 1
  }
  canvas.push_clip(vp.x, vp.y, vp.w, vp.h)
  if opts.background.a > 0 {
    canvas.clear_rect(vp.x, vp.y, vp.w, vp.h, opts.background)
  }
  let rz = @render.Rasterizer::new(canvas, vp)
  rz.cull = false
  rz.wireframe = opts.wireframe
  rz.wire_color = opts.wire_color
  rz.lighting = opts.lighting
  rz.eye_x = 0.0
  rz.eye_y = 0.0
  rz.eye_z = d_px
  let mat = @render.Material::textured(img, opts.filter)
  mat.lit = opts.lit
  mat.double_sided = true
  mat.specular = 0.35
  mat.shininess = 24.0
  mat.emissive = 0.0
  j = 0
  while j < gy {
    let mut i = 0
    while i < gx {
      let tl = j * cols + i
      let tr = tl + 1
      let bl = (j + 1) * cols + i
      let br = bl + 1
      let _ = rz.draw_triangle(rvs[bl], rvs[br], rvs[tr], mat)
      let _ = rz.draw_triangle(rvs[bl], rvs[tr], rvs[tl], mat)
      i += 1
    }
    j += 1
  }
  let st = stats_of(rz)
  canvas.pop_clip()
  st
}

// ============================================================================
// 3) render_cube — 立方体六面贴图
// ============================================================================

/// 立方体参数。用 `CubeOpts::new(vp)` 取得默认值后按需改字段。
pub(all) struct CubeOpts {
  mut vp : @render.Viewport
  /// 6 面贴图顺序：[前 +Z, 后 -Z, 右 +X, 左 -X, 上 +Y, 下 -Y]；缺省/不足用程序纹理。
  mut faces : Array[@render.Image]
  /// 倾斜角（度，CSS 视觉约定；默认 rotate_x=-22 让顶面可见、rotate_y=-32 让右面可见）。
  mut rotate_x : Float
  mut rotate_y : Float
  mut rotate_z : Float
  /// 相机距离（归一化世界单位；立方体半边长=1；默认 4.0）。
  mut perspective : Float
  mut background : @render.Color
  /// 光照（Lambert + Blinn-Phong）。
  mut lit : Bool
  mut lighting : @render.Lighting
  /// 背面剔除（默认开）。
  mut cull : Bool
  /// 线框叠加（每个面的三角边）。
  mut wireframe : Bool
  mut wire_color : @render.Color
}

/// 立方体默认参数（rotate_x=-22, rotate_y=-32，背面剔除，光照开）。
pub fn CubeOpts::new(vp : @render.Viewport) -> CubeOpts {
  let faces : Array[@render.Image] = []
  {
    vp,
    faces,
    rotate_x: -22.0,
    rotate_y: -32.0,
    rotate_z: 0.0,
    perspective: 4.0,
    background: @render.transparent(),
    lit: true,
    lighting: @render.Lighting::default_studio(),
    cull: true,
    wireframe: false,
    wire_color: @render.rgba(170, 225, 255, 130),
  }
}

/// 内部：立方体面变换（把 2×2 的 XY 平面放到对应面上，法线朝外）。
/// 面顺序：0 +Z, 1 -Z, 2 +X, 3 -X, 4 +Y, 5 -Y。
fn cube_face_matrix(face : Int) -> Mat4 {
  match face {
    0 => mat4_translate(0.0, 0.0, 1.0)
    1 => mat4_mul(mat4_translate(0.0, 0.0, -1.0), mat4_rotate_y(180.0))
    2 => mat4_mul(mat4_translate(1.0, 0.0, 0.0), mat4_rotate_y(90.0))
    3 => mat4_mul(mat4_translate(-1.0, 0.0, 0.0), mat4_rotate_y(-90.0))
    4 => mat4_mul(mat4_translate(0.0, 1.0, 0.0), mat4_rotate_x(-90.0))
    _ => mat4_mul(mat4_translate(0.0, -1.0, 0.0), mat4_rotate_x(90.0))
  }
}

/// 内部：返回立方体某面的贴图（缺省时程序生成）。
fn cube_face_image(opts : CubeOpts, face : Int) -> @render.Image {
  if face < opts.faces.length() {
    let img = opts.faces[face]
    if img.width > 0 && img.height > 0 {
      return img
    }
  }
  make_demo_art(384, 384, face * 13 + 5)
}

/// 渲染立方体六面贴图（光照/背面剔除/线框/透视）。只影响 `opts.vp` 区域。
pub fn render_cube(canvas : @render.Canvas, opts : CubeOpts) -> RenderStats {
  let vp = opts.vp
  let empty = {
    tris_submitted: 0,
    tris_culled: 0,
    tris_rasterized: 0,
    pixels_shaded: 0,
    pixels_covered: 0,
    pixels_blended: 0,
  }
  if vp.w <= 0 || vp.h <= 0 {
    return empty
  }
  let s_px = ff(vp.w).min(ff(vp.h)) * 0.27
  let d_px = opts.perspective.max(1.5) * s_px
  let near = (0.08 : Float) * s_px
  let far = (60.0 : Float) * s_px
  let cam : PseudoCam = {
    cx: ff(vp.w) * 0.5,
    cy: ff(vp.h) * 0.5,
    d: d_px,
    near,
    far,
  }
  let r = tilt_matrix(opts.rotate_x, opts.rotate_y, opts.rotate_z)
  let plane = Mesh::plane(2.0, 2.0, 1, 1)
  canvas.push_clip(vp.x, vp.y, vp.w, vp.h)
  if opts.background.a > 0 {
    canvas.clear_rect(vp.x, vp.y, vp.w, vp.h, opts.background)
  }
  let rz = @render.Rasterizer::new(canvas, vp)
  rz.cull = opts.cull
  rz.wireframe = opts.wireframe
  rz.wire_color = opts.wire_color
  rz.lighting = opts.lighting
  rz.eye_x = 0.0
  rz.eye_y = 0.0
  rz.eye_z = d_px
  let mut face = 0
  while face < 6 {
    let fm = cube_face_matrix(face)
    let img = cube_face_image(opts, face)
    // 平面 4 顶点：局部 → 面变换 → 立方体旋转 → 缩放 S
    let pos_w : Array[Vec3] = []
    let nrm_w : Array[Vec3] = []
    let mut i = 0
    while i < 4 {
      let lp = {
        x: plane.positions[i * 3],
        y: plane.positions[i * 3 + 1],
        z: plane.positions[i * 3 + 2],
      }
      let fp = fm.transform_point(lp)
      let rp = r.transform_point(fp)
      pos_w.push({ x: rp.x * s_px, y: rp.y * s_px, z: rp.z * s_px })
      let ln = {
        x: plane.normals[i * 3],
        y: plane.normals[i * 3 + 1],
        z: plane.normals[i * 3 + 2],
      }
      let fn_ = fm.transform_dir(ln)
      let rn = r.transform_dir(fn_).normalize()
      nrm_w.push(rn)
      i += 1
    }
    let mat = @render.Material::textured(img, @render.Filter::Bilinear)
    mat.lit = opts.lit
    mat.double_sided = false
    mat.specular = 0.35
    mat.shininess = 28.0
    let rvs : FixedArray[@render.RasterVertex] = FixedArray::make(
      4,
      @render.RasterVertex::new(),
    )
    let mut k = 0
    while k < 4 {
      let p = pos_w[k]
      let n = nrm_w[k]
      rvs[k] = pseudo_vertex(
        cam,
        p.x,
        p.y,
        p.z,
        n.x,
        n.y,
        n.z,
        plane.uvs[k * 2],
        plane.uvs[k * 2 + 1],
      )
      k += 1
    }
    // plane 索引：(bl, br, tr) / (bl, tr, tl) → 顶点顺序 [tl=0, tr=1, bl=2, br=3]
    let _ = rz.draw_triangle(rvs[2], rvs[3], rvs[1], mat)
    let _ = rz.draw_triangle(rvs[2], rvs[1], rvs[0], mat)
    face += 1
  }
  let st = stats_of(rz)
  canvas.pop_clip()
  st
}
