// hn/engine/render — 3D 软光栅：三角形光栅化 + z-buffer + 透视校正插值 + 纹理 + 光照 + alpha。
//
// 管线（规范实现，标量；热点循环用屏幕空间平面方程增量求值）：
//   场景层（scene）做顶点变换/裁剪 → 得到屏幕空间 `RasterVertex`（x,y 相对视口像素，
//   z 为 NDC 深度 0..1，inv_w = 1/w_clip，u/v + 世界法线 + 世界坐标）→ 本模块逐像素
//   半平面覆盖测试 + 透视校正插值（z / 1/w / u·inv_w / 法线·inv_w / 世界坐标·inv_w 均为
//   屏幕空间仿射函数，按行/按像素增量累加）→ 纹理采样 → Lambert + Blinn-Phong → z 测试
//   → straight-alpha over 混合写 Canvas。
//
// 约定：
// - 光栅器把三角形映射到 `Viewport` 区域；裁剪 = 视口 ∩ Canvas 当前 clip。
// - 正面判定：世界空间逆时针（CCW）三角形投影到 y 向下的屏幕后有向面积为负；
//   `cull=true` 时剔除有向面积 >= 0 的三角形。
// - z-buffer 存 NDC 深度（0 近、1 远），初始 1.0；深度测试 `z < zbuf[i]`。
// - 光照：环境光 + 任意个方向光；每像素归一化法线，Blinn-Phong 高光（指数取整，
//   用平方-乘法快速幂，避免逐像素 powf）。
// - 透明：alpha < 255 的像素与画布已有像素做 over 混合；alpha = 255 直接写。
//   alpha≈255（>=250）且 depth_write 时写深度；半透明像素不写深度（除非 blend 材质写深度）。

/// 方向光。方向 `(dx,dy,dz)` 指向**光源**（从表面指向光），构造时归一化；`r,g,b` 为强度×颜色。
pub(all) struct DirLight {
  dx : Float
  dy : Float
  dz : Float
  r : Float
  g : Float
  b : Float
}

/// 构造方向光（方向自动归一化）。
pub fn DirLight::new(
  dx : Float,
  dy : Float,
  dz : Float,
  r : Float,
  g : Float,
  b : Float,
) -> DirLight {
  let len = (dx * dx + dy * dy + dz * dz).sqrt()
  if len > 0.000001 {
    { dx: dx / len, dy: dy / len, dz: dz / len, r, g, b }
  } else {
    { dx: 0.0, dy: 1.0, dz: 0.0, r, g, b }
  }
}

/// 光照环境：环境光（线性强度）+ 方向光数组。
pub(all) struct Lighting {
  ar : Float
  ag : Float
  ab : Float
  dirs : FixedArray[DirLight]
}

/// 只有环境光（无方向光）。
pub fn Lighting::new(ar : Float, ag : Float, ab : Float) -> Lighting {
  let empty : FixedArray[DirLight] = []
  { ar, ag, ab, dirs: empty }
}

/// 设置方向光列表（复用传入数组）。
pub fn Lighting::with_dirs(self : Lighting, dirs : FixedArray[DirLight]) -> Lighting {
  { ar: self.ar, ag: self.ag, ab: self.ab, dirs }
}

/// 经典三点式默认光：主光从右前上方来 + 冷色补光 + 环境光。
pub fn Lighting::default_studio() -> Lighting {
  let dirs : FixedArray[DirLight] = [
    DirLight::new(0.45, 0.75, 0.65, 0.95, 0.93, 0.88),
    DirLight::new(-0.7, 0.15, 0.35, 0.22, 0.3, 0.45),
  ]
  { ar: 0.3, ag: 0.32, ab: 0.38, dirs }
}

/// 表面材质。所有字段可修改（`pub(all)` + `mut`）。
pub(all) struct Material {
  mut color : Color
  mut texture : Image?
  mut filter : Filter
  mut alpha : Float
  mut lit : Bool
  mut specular : Float
  mut shininess : Float
  mut emissive : Float
  mut double_sided : Bool
  mut blend : Bool
  mut depth_write : Bool
}

/// 默认受光材质（纯色，Lambert + 轻微高光）。
pub fn Material::new(color : Color) -> Material {
  {
    color,
    texture: None,
    filter: Filter::Bilinear,
    alpha: 1.0,
    lit: true,
    specular: 0.25,
    shininess: 32.0,
    emissive: 0.0,
    double_sided: false,
    blend: false,
    depth_write: true,
  }
}

/// 无光照纯色材质（UI 层/自发光）。
pub fn Material::unlit(color : Color) -> Material {
  let m = Material::new(color)
  m.lit = false
  m.specular = 0.0
  m
}

/// 无光照贴图材质（图片卡/图片网格默认；颜色乘纹理）。
pub fn Material::textured(image : Image, filter : Filter) -> Material {
  let m = Material::new(rgb(255, 255, 255))
  m.lit = false
  m.specular = 0.0
  m.texture = Some(image)
  m.filter = filter
  m
}

/// 三角形顶点（屏幕空间 + 插值属性）。
pub(all) struct RasterVertex {
  mut x : Float
  mut y : Float
  mut z : Float
  mut inv_w : Float
  mut u : Float
  mut v : Float
  mut nx : Float
  mut ny : Float
  mut nz : Float
  mut wx : Float
  mut wy : Float
  mut wz : Float
}

/// 零值顶点（inv_w=1）。
pub fn RasterVertex::new() -> RasterVertex {
  {
    x: 0.0,
    y: 0.0,
    z: 0.0,
    inv_w: 1.0,
    u: 0.0,
    v: 0.0,
    nx: 0.0,
    ny: 0.0,
    nz: 1.0,
    wx: 0.0,
    wy: 0.0,
    wz: 0.0,
  }
}

/// 软件光栅器：绑定 Canvas + Viewport + z-buffer + 光照/剔除/线框设置。
/// 构造后可由调用方修改 `eye_*`、`lighting`、`cull`、`wireframe` 等字段。
pub(all) struct Rasterizer {
  canvas : Canvas
  vp : Viewport
  zbuf : FixedArray[Float]
  mut eye_x : Float
  mut eye_y : Float
  mut eye_z : Float
  mut lighting : Lighting
  mut cull : Bool
  mut wireframe : Bool
  mut wire_color : Color
  // 统计（基准/诊断）
  mut tris_submitted : Int
  mut tris_culled : Int
  mut tris_rasterized : Int
  mut pixels_shaded : Int
  mut pixels_covered : Int
  mut pixels_blended : Int
  // 视口内有效裁剪范围（相对视口坐标；已与 Canvas clip 求交）
  clip_x0 : Int
  clip_y0 : Int
  clip_x1 : Int
  clip_y1 : Int
}

/// 新建光栅器。`vp` 指定画布内区域；z-buffer 尺寸为 vp.w × vp.h（自动清为 1.0）。
pub fn Rasterizer::new(canvas : Canvas, vp : Viewport) -> Rasterizer {
  let w = if vp.w < 0 { 0 } else { vp.w }
  let h = if vp.h < 0 { 0 } else { vp.h }
  let zbuf : FixedArray[Float] = FixedArray::make(w * h, 1.0)
  let gx0 = vp.x.max(0).max(canvas.clip_x0)
  let gy0 = vp.y.max(0).max(canvas.clip_y0)
  let gx1 = (vp.x + w).min(canvas.width).min(canvas.clip_x1)
  let gy1 = (vp.y + h).min(canvas.height).min(canvas.clip_y1)
  {
    canvas,
    vp: { x: vp.x, y: vp.y, w, h },
    zbuf,
    eye_x: 0.0,
    eye_y: 0.0,
    eye_z: 3.0,
    lighting: Lighting::default_studio(),
    cull: false,
    wireframe: false,
    wire_color: rgba(160, 210, 255, 110),
    tris_submitted: 0,
    tris_culled: 0,
    tris_rasterized: 0,
    pixels_shaded: 0,
    pixels_covered: 0,
    pixels_blended: 0,
    clip_x0: gx0 - vp.x,
    clip_y0: gy0 - vp.y,
    clip_x1: gx1 - vp.x,
    clip_y1: gy1 - vp.y,
  }
}

/// 清空 z-buffer 为 1.0（保留累计统计）。
pub fn Rasterizer::clear_depth(self : Rasterizer) -> Unit {
  let n = self.zbuf.length()
  let mut i = 0
  while i < n {
    self.zbuf[i] = 1.0
    i += 1
  }
}

/// 重置统计计数。
pub fn Rasterizer::reset_stats(self : Rasterizer) -> Unit {
  self.tris_submitted = 0
  self.tris_culled = 0
  self.tris_rasterized = 0
  self.pixels_shaded = 0
  self.pixels_covered = 0
  self.pixels_blended = 0
}

/// 内部：快速整数幂（Blinn-Phong 高光；避免逐像素调用 powf）。
fn powi(x : Float, e : Int) -> Float {
  let mut r : Float = 1.0
  let mut b = x
  let mut n = e
  while n > 0 {
    if (n & 1) == 1 {
      r = r * b
    }
    b = b * b
    n = n >> 1
  }
  r
}

/// 内部：Blinn-Phong 逐像素光照（基色 0..1；返回 0..255 颜色；alpha 原样）。
fn shade_lit(
  r : Float,
  g : Float,
  b : Float,
  alpha8 : Int,
  nx : Float,
  ny : Float,
  nz : Float,
  wx : Float,
  wy : Float,
  wz : Float,
  eye_x : Float,
  eye_y : Float,
  eye_z : Float,
  ar : Float,
  ag : Float,
  ab : Float,
  dirs : FixedArray[DirLight],
  spec_strength : Float,
  shin : Int,
  emissive : Float,
  double_sided : Bool,
) -> Color {
  let nlen = (nx * nx + ny * ny + nz * nz).sqrt()
  let mut nnx = nx
  let mut nny = ny
  let mut nnz = nz
  if nlen > 0.000001 {
    let inv : Float = 1.0 / nlen
    nnx = nx * inv
    nny = ny * inv
    nnz = nz * inv
  }
  let mut vx = eye_x - wx
  let mut vy = eye_y - wy
  let mut vz = eye_z - wz
  let vlen = (vx * vx + vy * vy + vz * vz).sqrt()
  if vlen > 0.000001 {
    let inv : Float = 1.0 / vlen
    vx = vx * inv
    vy = vy * inv
    vz = vz * inv
  }
  if double_sided {
    if nnx * vx + nny * vy + nnz * vz < 0.0 {
      nnx = -nnx
      nny = -nny
      nnz = -nnz
    }
  }
  let mut cr = ar * r
  let mut cg = ag * g
  let mut cb = ab * b
  let nd = dirs.length()
  let mut i = 0
  while i < nd {
    let l = dirs[i]
    let ndotl = (nnx * l.dx + nny * l.dy + nnz * l.dz).max(0.0)
    if ndotl > 0.0 {
      cr += r * ndotl * l.r
      cg += g * ndotl * l.g
      cb += b * ndotl * l.b
      if spec_strength > 0.0 {
        let mut hx = l.dx + vx
        let mut hy = l.dy + vy
        let mut hz = l.dz + vz
        let hl = (hx * hx + hy * hy + hz * hz).sqrt()
        if hl > 0.000001 {
          let inv : Float = 1.0 / hl
          hx = hx * inv
          hy = hy * inv
          hz = hz * inv
        }
        let ndoth = (nnx * hx + nny * hy + nnz * hz).max(0.0)
        if ndoth > 0.0 {
          let sp = powi(ndoth, shin) * spec_strength * ndotl
          cr += sp * l.r
          cg += sp * l.g
          cb += sp * l.b
        }
      }
    }
    i += 1
  }
  if emissive > 0.0 {
    cr += r * emissive
    cg += g * emissive
    cb += b * emissive
  }
  { r: clamp_u8(cr * 255.0), g: clamp_u8(cg * 255.0), b: clamp_u8(cb * 255.0), a: alpha8 }
}

/// 内部：把颜色 over 混合进画布像素（`di` 为像素字节偏移）。仅在 alpha<255 时调用。
fn blend_at(pix : FixedArray[Byte], di : Int, r : Int, g : Int, b : Int, a : Int) -> Unit {
  let da = pix[di + 3].to_int()
  if da == 0 {
    pix[di] = r.to_byte()
    pix[di + 1] = g.to_byte()
    pix[di + 2] = b.to_byte()
    pix[di + 3] = a.to_byte()
    return
  }
  let sa : Float = to_f(a) / 255.0
  let inv : Float = 1.0 - sa
  if da == 255 {
    pix[di] = clamp_u8(to_f(pix[di].to_int()) * inv + to_f(r) * sa).to_byte()
    pix[di + 1] = clamp_u8(to_f(pix[di + 1].to_int()) * inv + to_f(g) * sa).to_byte()
    pix[di + 2] = clamp_u8(to_f(pix[di + 2].to_int()) * inv + to_f(b) * sa).to_byte()
    pix[di + 3] = b'\xFF'
  } else {
    let dn : Float = to_f(da) / 255.0
    let oa : Float = sa + dn * inv
    let inv_oa : Float = 1.0 / oa
    let or = (to_f(r) * sa + to_f(pix[di].to_int()) * dn * inv) * inv_oa
    let og = (to_f(g) * sa + to_f(pix[di + 1].to_int()) * dn * inv) * inv_oa
    let ob = (to_f(b) * sa + to_f(pix[di + 2].to_int()) * dn * inv) * inv_oa
    pix[di] = clamp_u8(or).to_byte()
    pix[di + 1] = clamp_u8(og).to_byte()
    pix[di + 2] = clamp_u8(ob).to_byte()
    pix[di + 3] = clamp_u8(oa * 255.0).to_byte()
  }
}

/// 内部：仿射属性 f 在屏幕空间的偏导（f 在三角形三顶点取值为 fa/fb/fc）。
/// 结果 (df/dx, df/dy)；`ux,uy = b-a`，`vx,vy = c-a`，`inv_area = 1/det`（det>0）。
fn attr_deriv(
  fa : Float,
  fb : Float,
  fc : Float,
  ux : Float,
  uy : Float,
  vx : Float,
  vy : Float,
  inv_area : Float,
) -> (Float, Float) {
  let fdx = ((fb - fa) * vy - (fc - fa) * uy) * inv_area
  let fdy = ((fc - fa) * ux - (fb - fa) * vx) * inv_area
  (fdx, fdy)
}

/// 光栅化并着色一个三角形。返回是否至少写入/混合了一个像素。
pub fn Rasterizer::draw_triangle(
  self : Rasterizer,
  a : RasterVertex,
  b : RasterVertex,
  c : RasterVertex,
  mat : Material,
) -> Bool {
  self.tris_submitted += 1
  let area0 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
  if area0.abs() < 0.000001 {
    self.tris_culled += 1
    return false
  }
  if self.cull && area0 >= 0.0 {
    self.tris_culled += 1
    return false
  }
  // 统一成 area>0：若 area<0 交换 b/c（几何不变，覆盖测试恒为 e>=0）
  let v1 = if area0 > 0.0 { b } else { c }
  let v2 = if area0 > 0.0 { c } else { b }
  let area = area0.abs()
  let inv_area : Float = 1.0 / area
  // 包围盒
  let minx = a.x.min(v1.x).min(v2.x)
  let maxx = a.x.max(v1.x).max(v2.x)
  let miny = a.y.min(v1.y).min(v2.y)
  let maxy = a.y.max(v1.y).max(v2.y)
  let bx0 = minx.floor().to_int().max(self.clip_x0)
  let by0 = miny.floor().to_int().max(self.clip_y0)
  let bx1 = maxx.ceil().to_int().min(self.clip_x1)
  let by1 = maxy.ceil().to_int().min(self.clip_y1)
  if bx0 >= bx1 || by0 >= by1 {
    return false
  }
  self.tris_rasterized += 1
  let ax = a.x
  let ay = a.y
  let ux = v1.x - ax
  let uy = v1.y - ay
  let vx = v2.x - ax
  let vy = v2.y - ay
  let px0 = to_f(bx0) + 0.5
  let py0 = to_f(by0) + 0.5
  let dx0 = px0 - ax
  let dy0 = py0 - ay
  // 半平面边函数增量（e0: a 的权重边 b→c；e1: b；e2: c）。
  // 以 v1/v2 顺序：e0 = (v2-v1)×(p-v1)，e1 = (a-v2)×(p-v2)，e2 = (v1-a)×(p-a)
  let e0_dx = -(v2.y - v1.y)
  let e0_dy = v2.x - v1.x
  let e1_dx = -(ay - v2.y)
  let e1_dy = ax - v2.x
  let e2_dx = -(v1.y - ay)
  let e2_dy = v1.x - ax
  let e0_row = (v2.x - v1.x) * (py0 - v1.y) - (v2.y - v1.y) * (px0 - v1.x)
  let e1_row = (ax - v2.x) * (py0 - v2.y) - (ay - v2.y) * (px0 - v2.x)
  let e2_row = (v1.x - ax) * (py0 - ay) - (v1.y - ay) * (px0 - ax)
  // 仿射属性：值 = f0 + fdx*(x-px0) + fdy*(y-py0)
  let a_z = attr_deriv(a.z, v1.z, v2.z, ux, uy, vx, vy, inv_area)
  let z_dx = a_z.0
  let z_dy = a_z.1
  let z_row = a.z + z_dx * dx0 + z_dy * dy0
  let pix = self.canvas.pixels
  let cw = self.canvas.width
  let ox = self.vp.x
  let oy = self.vp.y
  let zbuf = self.zbuf
  let vw = self.vp.w
  let depth_write = mat.depth_write
  let base = mat.color
  let alpha_mul = mat.alpha
  let tex_filter = mat.filter
  let lit = mat.lit
  let has_tex = mat.texture is Some(_)
  let mut wrote = false
  let mut cnt_shaded = 0
  let mut cnt_covered = 0
  let mut cnt_blended = 0
  if !lit {
    if has_tex {
      // ---------------- 无光贴图路径 ----------------
      let img = match mat.texture {
        Some(im) => im
        None => Image::new(1, 1, rgb(255, 255, 255))
      }
      let mr = to_f(base.r) / 255.0
      let mg = to_f(base.g) / 255.0
      let mb = to_f(base.b) / 255.0
      let ma = alpha_mul * to_f(base.a) / 255.0
      let iw_d = attr_deriv(a.inv_w, v1.inv_w, v2.inv_w, ux, uy, vx, vy, inv_area)
      let iw_dx = iw_d.0
      let iw_dy = iw_d.1
      let iw_row = a.inv_w + iw_dx * dx0 + iw_dy * dy0
      let qu_d = attr_deriv(a.u * a.inv_w, v1.u * v1.inv_w, v2.u * v2.inv_w, ux, uy, vx, vy, inv_area)
      let qu_dx = qu_d.0
      let qu_dy = qu_d.1
      let qu_row = a.u * a.inv_w + qu_dx * dx0 + qu_dy * dy0
      let qv_d = attr_deriv(a.v * a.inv_w, v1.v * v1.inv_w, v2.v * v2.inv_w, ux, uy, vx, vy, inv_area)
      let qv_dx = qv_d.0
      let qv_dy = qv_d.1
      let qv_row = a.v * a.inv_w + qv_dx * dx0 + qv_dy * dy0
      let mut yy = by0
      let mut e0r = e0_row
      let mut e1r = e1_row
      let mut e2r = e2_row
      let mut zr = z_row
      let mut iwr = iw_row
      let mut qur = qu_row
      let mut qvr = qv_row
      while yy < by1 {
        let mut e0 = e0r
        let mut e1 = e1r
        let mut e2 = e2r
        let mut z = zr
        let mut iw = iwr
        let mut qu = qur
        let mut qv = qvr
        let mut zi = yy * vw + bx0
        let mut di = ((oy + yy) * cw + ox + bx0) * 4
        let mut xx = bx0
        while xx < bx1 {
          if e0 >= 0.0 && e1 >= 0.0 && e2 >= 0.0 {
            if z < zbuf[zi] {
              cnt_shaded += 1
              let inv_iw : Float = if iw.abs() > 0.0000001 { 1.0 / iw } else { 1.0 }
              let tc = img.sample(qu * inv_iw, qv * inv_iw, tex_filter)
              let a8 = clamp_u8(ma * to_f(tc.a))
              if a8 > 0 {
                let rr = clamp_u8(to_f(tc.r) * mr)
                let gg = clamp_u8(to_f(tc.g) * mg)
                let bb = clamp_u8(to_f(tc.b) * mb)
                cnt_covered += 1
                if a8 >= 255 {
                  if depth_write {
                    zbuf[zi] = z
                  }
                  pix[di] = rr.to_byte()
                  pix[di + 1] = gg.to_byte()
                  pix[di + 2] = bb.to_byte()
                  pix[di + 3] = b'\xFF'
                } else {
                  cnt_blended += 1
                  if depth_write && a8 >= 250 {
                    zbuf[zi] = z
                  }
                  blend_at(pix, di, rr, gg, bb, a8)
                }
                wrote = true
              }
            }
          }
          e0 += e0_dx
          e1 += e1_dx
          e2 += e2_dx
          z += z_dx
          iw += iw_dx
          qu += qu_dx
          qv += qv_dx
          zi += 1
          di += 4
          xx += 1
        }
        e0r += e0_dy
        e1r += e1_dy
        e2r += e2_dy
        zr += z_dy
        iwr += iw_dy
        qur += qu_dy
        qvr += qv_dy
        yy += 1
      }
    } else {
      // ---------------- 无光纯色路径 ----------------
      let cr = base.r
      let cg = base.g
      let cb = base.b
      let a8 = clamp_u8(alpha_mul * to_f(base.a))
      if a8 > 0 {
        let mut yy = by0
        let mut e0r = e0_row
        let mut e1r = e1_row
        let mut e2r = e2_row
        let mut zr = z_row
        while yy < by1 {
          let mut e0 = e0r
          let mut e1 = e1r
          let mut e2 = e2r
          let mut z = zr
          let mut zi = yy * vw + bx0
          let mut di = ((oy + yy) * cw + ox + bx0) * 4
          let mut xx = bx0
          while xx < bx1 {
            if e0 >= 0.0 && e1 >= 0.0 && e2 >= 0.0 {
              if z < zbuf[zi] {
                cnt_shaded += 1
                cnt_covered += 1
                if a8 >= 255 {
                  if depth_write {
                    zbuf[zi] = z
                  }
                  pix[di] = cr.to_byte()
                  pix[di + 1] = cg.to_byte()
                  pix[di + 2] = cb.to_byte()
                  pix[di + 3] = b'\xFF'
                } else {
                  cnt_blended += 1
                  if depth_write && a8 >= 250 {
                    zbuf[zi] = z
                  }
                  blend_at(pix, di, cr, cg, cb, a8)
                }
                wrote = true
              }
            }
            e0 += e0_dx
            e1 += e1_dx
            e2 += e2_dx
            z += z_dx
            zi += 1
            di += 4
            xx += 1
          }
          e0r += e0_dy
          e1r += e1_dy
          e2r += e2_dy
          zr += z_dy
          yy += 1
        }
      }
    }
  } else {
    // ---------------- 受光路径（Lambert + Blinn-Phong） ----------------
    let lighting = self.lighting
    let ar = lighting.ar
    let ag = lighting.ag
    let ab = lighting.ab
    let dirs = lighting.dirs
    let eye_x = self.eye_x
    let eye_y = self.eye_y
    let eye_z = self.eye_z
    let spec = mat.specular
    let shin : Int = if spec > 0.0 {
      mat.shininess.round().to_int().clamp(min=1, max=256)
    } else {
      1
    }
    let emissive = mat.emissive
    let double_sided = mat.double_sided
    let br0 = to_f(base.r) / 255.0
    let bg0 = to_f(base.g) / 255.0
    let bb0 = to_f(base.b) / 255.0
    let am = alpha_mul * to_f(base.a) / 255.0
    let iw_d = attr_deriv(a.inv_w, v1.inv_w, v2.inv_w, ux, uy, vx, vy, inv_area)
    let iw_dx = iw_d.0
    let iw_dy = iw_d.1
    let iw_row = a.inv_w + iw_dx * dx0 + iw_dy * dy0
    let qu_d = attr_deriv(a.u * a.inv_w, v1.u * v1.inv_w, v2.u * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qu_dx = qu_d.0
    let qu_dy = qu_d.1
    let qu_row = a.u * a.inv_w + qu_dx * dx0 + qu_dy * dy0
    let qv_d = attr_deriv(a.v * a.inv_w, v1.v * v1.inv_w, v2.v * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qv_dx = qv_d.0
    let qv_dy = qv_d.1
    let qv_row = a.v * a.inv_w + qv_dx * dx0 + qv_dy * dy0
    let qnx_d = attr_deriv(a.nx * a.inv_w, v1.nx * v1.inv_w, v2.nx * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qnx_dx = qnx_d.0
    let qnx_dy = qnx_d.1
    let qnx_row = a.nx * a.inv_w + qnx_dx * dx0 + qnx_dy * dy0
    let qny_d = attr_deriv(a.ny * a.inv_w, v1.ny * v1.inv_w, v2.ny * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qny_dx = qny_d.0
    let qny_dy = qny_d.1
    let qny_row = a.ny * a.inv_w + qny_dx * dx0 + qny_dy * dy0
    let qnz_d = attr_deriv(a.nz * a.inv_w, v1.nz * v1.inv_w, v2.nz * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qnz_dx = qnz_d.0
    let qnz_dy = qnz_d.1
    let qnz_row = a.nz * a.inv_w + qnz_dx * dx0 + qnz_dy * dy0
    let qwx_d = attr_deriv(a.wx * a.inv_w, v1.wx * v1.inv_w, v2.wx * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qwx_dx = qwx_d.0
    let qwx_dy = qwx_d.1
    let qwx_row = a.wx * a.inv_w + qwx_dx * dx0 + qwx_dy * dy0
    let qwy_d = attr_deriv(a.wy * a.inv_w, v1.wy * v1.inv_w, v2.wy * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qwy_dx = qwy_d.0
    let qwy_dy = qwy_d.1
    let qwy_row = a.wy * a.inv_w + qwy_dx * dx0 + qwy_dy * dy0
    let qwz_d = attr_deriv(a.wz * a.inv_w, v1.wz * v1.inv_w, v2.wz * v2.inv_w, ux, uy, vx, vy, inv_area)
    let qwz_dx = qwz_d.0
    let qwz_dy = qwz_d.1
    let qwz_row = a.wz * a.inv_w + qwz_dx * dx0 + qwz_dy * dy0
    let img = match mat.texture {
      Some(im) => im
      None => Image::new(1, 1, rgb(255, 255, 255))
    }
    let mut yy = by0
    let mut e0r = e0_row
    let mut e1r = e1_row
    let mut e2r = e2_row
    let mut zr = z_row
    let mut iwr = iw_row
    let mut qur = qu_row
    let mut qvr = qv_row
    let mut qnxr = qnx_row
    let mut qnyr = qny_row
    let mut qnzr = qnz_row
    let mut qwxr = qwx_row
    let mut qwyr = qwy_row
    let mut qwzr = qwz_row
    while yy < by1 {
      let mut e0 = e0r
      let mut e1 = e1r
      let mut e2 = e2r
      let mut z = zr
      let mut iw = iwr
      let mut qu = qur
      let mut qv = qvr
      let mut qnx = qnxr
      let mut qny = qnyr
      let mut qnz = qnzr
      let mut qwx = qwxr
      let mut qwy = qwyr
      let mut qwz = qwzr
      let mut zi = yy * vw + bx0
      let mut di = ((oy + yy) * cw + ox + bx0) * 4
      let mut xx = bx0
      while xx < bx1 {
        if e0 >= 0.0 && e1 >= 0.0 && e2 >= 0.0 {
          if z < zbuf[zi] {
            cnt_shaded += 1
            let inv_iw : Float = if iw.abs() > 0.0000001 { 1.0 / iw } else { 1.0 }
            let mut br = br0
            let mut bg = bg0
            let mut bb = bb0
            let mut a8 = clamp_u8(am * 255.0)
            if has_tex {
              let tc = img.sample(qu * inv_iw, qv * inv_iw, tex_filter)
              br = br0 * to_f(tc.r) * (1.0 / 255.0)
              bg = bg0 * to_f(tc.g) * (1.0 / 255.0)
              bb = bb0 * to_f(tc.b) * (1.0 / 255.0)
              a8 = clamp_u8(am * to_f(tc.a))
            }
            if a8 > 0 {
              let out = shade_lit(
                br,
                bg,
                bb,
                a8,
                qnx * inv_iw,
                qny * inv_iw,
                qnz * inv_iw,
                qwx * inv_iw,
                qwy * inv_iw,
                qwz * inv_iw,
                eye_x,
                eye_y,
                eye_z,
                ar,
                ag,
                ab,
                dirs,
                spec,
                shin,
                emissive,
                double_sided,
              )
              cnt_covered += 1
              if a8 >= 255 {
                if depth_write {
                  zbuf[zi] = z
                }
                pix[di] = out.r.to_byte()
                pix[di + 1] = out.g.to_byte()
                pix[di + 2] = out.b.to_byte()
                pix[di + 3] = b'\xFF'
              } else {
                cnt_blended += 1
                if depth_write && a8 >= 250 {
                  zbuf[zi] = z
                }
                blend_at(pix, di, out.r, out.g, out.b, a8)
              }
              wrote = true
            }
          }
        }
        e0 += e0_dx
        e1 += e1_dx
        e2 += e2_dx
        z += z_dx
        iw += iw_dx
        qu += qu_dx
        qv += qv_dx
        qnx += qnx_dx
        qny += qny_dx
        qnz += qnz_dx
        qwx += qwx_dx
        qwy += qwy_dx
        qwz += qwz_dx
        zi += 1
        di += 4
        xx += 1
      }
      e0r += e0_dy
      e1r += e1_dy
      e2r += e2_dy
      zr += z_dy
      iwr += iw_dy
      qur += qu_dy
      qvr += qv_dy
      qnxr += qnx_dy
      qnyr += qny_dy
      qnzr += qnz_dy
      qwxr += qwx_dy
      qwyr += qwy_dy
      qwzr += qwz_dy
      yy += 1
    }
  }
  self.pixels_shaded += cnt_shaded
  self.pixels_covered += cnt_covered
  self.pixels_blended += cnt_blended
  if self.wireframe {
    let wc = self.wire_color
    let oxf = to_f(ox)
    let oyf = to_f(oy)
    self.canvas.draw_line(oxf + a.x, oyf + a.y, oxf + b.x, oyf + b.y, wc)
    self.canvas.draw_line(oxf + b.x, oyf + b.y, oxf + c.x, oyf + c.y, wc)
    self.canvas.draw_line(oxf + c.x, oyf + c.y, oxf + a.x, oyf + a.y, wc)
  }
  wrote
}
