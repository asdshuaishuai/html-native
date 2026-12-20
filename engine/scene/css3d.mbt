// hn/engine/scene — CSS 3D 变换辅助（矩阵、投影、深度排序、命中测试、图层透视渲染）。
//
// 与 CSS 的对应关系：
// - CSS 局部坐标：x 向右、y 向下、z 朝向观察者；元素左上角为 (0,0)，z=0 在元素平面。
// - `css_rotate_x/y/z` 的矩阵与 CSS 规范一致（rotateX 正值顶边后仰；rotateY 正值右边后仰；
//   rotateZ 正值屏幕顺时针）。注意：本文件矩阵作用于 y 向下的 CSS 局部坐标；
//   `math.mbt` 的 `mat4_rotate_*` 是同一矩阵公式，但网格世界坐标 y 向上。
// - `css_perspective(d)`：w' = 1 - z/d（CSS perspective(d)，d 为像素）。
// - `css_layer_matrix(...)` 把「元素本地坐标 (0..w, 0..h)」映射到父容器/画布屏幕坐标（像素）：
//     M = T(persp_origin) · P(d) · T(-persp_origin) · T(x,y) · T(origin) · transform · T(-origin)
//   其中 transform 由 `css_rotate_x`/`css_rotate_y`/`css_rotate_z`/`css_translate3d`/`css_scale3d`
//   按 CSS 书写顺序左乘组合（`mat4_mul`：先写的在右，后写的在左），例如
//     `css_rotate_y(20) * css_rotate_x(-8) * css_translate_z(40)`。
// - 投影：`css_project_point(m, x, y, z)` 返回齐次 (x', y', z', w')；
//   屏幕坐标 = (x'/w', y'/w')（与 m 的输出同一坐标系，像素）。w' <= 0 表示在观察者之后。
// - 深度排序：`css_depth(m, x, y)` 返回 z'/w'（越大越靠近观察者）；画家算法按升序（远→近）绘制。
// - 命中测试：`css_hit_test(m, w, h, px, py)` 把本地矩形四角投影为凸四边形，判断屏幕点是否在其中
//   （对 z=0 平面的元素精确；对带 z 平移的平面同样成立）。
//
// 说明：CSS 3D 图层的实际绘制可直接用 `render_css_image_layer`（透视校正纹理四边形，
// 支持 4 角近平面裁剪），也可把矩阵交给宿主/其它 2D 图层路径。

/// CSS `perspective(d)` 矩阵：w' = 1 - z/d。
pub fn css_perspective(d : Float) -> Mat4 {
  let dd : Float = if d.abs() < 0.001 { 0.001 } else { d }
  let m = mat4_identity()
  m.m[11] = -(1.0 : Float) / dd
  m
}

/// CSS `translate3d(x, y, z)`。
pub fn css_translate3d(x : Float, y : Float, z : Float) -> Mat4 {
  mat4_translate(x, y, z)
}

/// CSS `scale3d(x, y, z)`。
pub fn css_scale3d(x : Float, y : Float, z : Float) -> Mat4 {
  mat4_scale(x, y, z)
}

/// CSS `rotateX(deg)`（y 向下坐标；正值顶边后仰）。
pub fn css_rotate_x(deg : Float) -> Mat4 {
  mat4_rotate_x(deg)
}

/// CSS `rotateY(deg)`（y 向下坐标；正值右边后仰）。
pub fn css_rotate_y(deg : Float) -> Mat4 {
  mat4_rotate_y(deg)
}

/// CSS `rotateZ(deg)`（y 向下坐标；正值屏幕顺时针）。
pub fn css_rotate_z(deg : Float) -> Mat4 {
  mat4_rotate_z(deg)
}

/// `transform-origin`：把变换围绕 (ox, oy, oz) 进行，返回 `T(o) * m * T(-o)`。
pub fn css_transform_origin(m : Mat4, ox : Float, oy : Float, oz : Float) -> Mat4 {
  mat4_mul(
    mat4_translate(ox, oy, oz),
    mat4_mul(m, mat4_translate(-ox, -oy, -oz)),
  )
}

/// `perspective-origin`：把透视投影的消失点放在 (pox, poy)，返回 `T(po) * P(d) * T(-po)`。
pub fn css_perspective_about(d : Float, pox : Float, poy : Float) -> Mat4 {
  mat4_mul(
    mat4_translate(pox, poy, 0.0),
    mat4_mul(css_perspective(d), mat4_translate(-pox, -poy, 0.0)),
  )
}

/// 组装一个 CSS 3D 图层的完整本地→屏幕矩阵。
/// - `x,y`：元素布局左上角（父/画布坐标，像素）；`w,h`：元素尺寸（像素）。
/// - `transform`：元素 transform（如 `css_rotate_y(20)`；不含 perspective/origin）。
/// - `perspective`：perspective 距离（像素；<=0 表示无透视）。
/// - `persp_origin_x/y`：perspective-origin（父/画布坐标；如父容器中心）。
/// - `origin_x/y`：transform-origin（元素本地坐标；默认 w/2, h/2）。
/// - 若 perspective<=0，忽略 perspective-origin，等价于无透视的仿射变换。
pub fn css_layer_matrix(
  x : Float,
  y : Float,
  w : Float,
  h : Float,
  transform : Mat4,
  perspective : Float,
  persp_origin_x : Float,
  persp_origin_y : Float,
  origin_x : Float,
  origin_y : Float,
) -> Mat4 {
  css_layer_matrix_z(x, y, w, h, transform, perspective, persp_origin_x, persp_origin_y, origin_x, origin_y, 0.0)
}

pub fn css_layer_matrix_z(
  x : Float,
  y : Float,
  w : Float,
  h : Float,
  transform : Mat4,
  perspective : Float,
  persp_origin_x : Float,
  persp_origin_y : Float,
  origin_x : Float,
  origin_y : Float,
  origin_z : Float,
) -> Mat4 {
  let _ = w
  let _ = h
  let placed = mat4_mul(
    mat4_translate(x + origin_x, y + origin_y, origin_z),
    mat4_mul(transform, mat4_translate(-origin_x, -origin_y, -origin_z)),
  )
  if perspective > 0.0 {
    mat4_mul(css_perspective_about(perspective, persp_origin_x, persp_origin_y), placed)
  } else {
    placed
  }
}

/// 变换本地点 → 齐次 (x', y', w')。z 传 0 即元素平面。
pub fn css_project_point(m : Mat4, x : Float, y : Float, z : Float) -> Vec4 {
  m.transform_vec4({ x, y, z, w: 1.0 })
}

/// 投影本地点 → 屏幕像素 (x'/w', y'/w')；第三分量为 w'（<=0 表示在观察者之后）。
pub fn css_screen_point(m : Mat4, x : Float, y : Float, z : Float) -> Vec3 {
  let p = m.transform_vec4({ x, y, z, w: 1.0 })
  let iw : Float = if p.w.abs() > 0.0000001 { 1.0 / p.w } else { 0.0 }
  { x: p.x * iw, y: p.y * iw, z: p.w }
}

/// 投影元素四角（本地 (0,0),(w,0),(w,h),(0,h)，z=0）→ 屏幕 (x, y, w) 数组。
pub fn css_project_quad(m : Mat4, w : Float, h : Float) -> FixedArray[Vec3] {
  let pts : FixedArray[Vec3] = FixedArray::make(4, { x: 0.0, y: 0.0, z: 0.0 })
  pts[0] = css_screen_point(m, 0.0, 0.0, 0.0)
  pts[1] = css_screen_point(m, w, 0.0, 0.0)
  pts[2] = css_screen_point(m, w, h, 0.0)
  pts[3] = css_screen_point(m, 0.0, h, 0.0)
  pts
}

/// 内部：点是否在凸四边形内（叉积同号；支持屏幕 y 向下/任意绕向）。
fn point_in_convex_quad(quad : FixedArray[Vec3], px : Float, py : Float) -> Bool {
  let mut pos = 0
  let mut neg = 0
  let mut i = 0
  while i < 4 {
    let a = quad[i]
    let b = quad[(i + 1) % 4]
    let cross = (b.x - a.x) * (py - a.y) - (b.y - a.y) * (px - a.x)
    if cross > 0.0 {
      pos += 1
    } else if cross < 0.0 {
      neg += 1
    }
    i += 1
  }
  pos == 0 || neg == 0
}

/// 命中测试：屏幕点 (px, py) 是否落在元素本地矩形投影出的凸四边形内。
/// `m` 为 `css_layer_matrix` 结果（或任何本地→屏幕矩阵）；四角任一 w' <= 0 时返回 false。
pub fn css_hit_test(m : Mat4, w : Float, h : Float, px : Float, py : Float) -> Bool {
  let quad = css_project_quad(m, w, h)
  let mut i = 0
  while i < 4 {
    if quad[i].z <= 0.000001 {
      return false
    }
    i += 1
  }
  point_in_convex_quad(quad, px, py)
}

/// 深度键：本地 (x, y, 0) 投影后的 z'/w'；越大越靠近观察者。
/// 画家算法：按该值升序（小→大）绘制多个 CSS 3D 图层。
pub fn css_depth(m : Mat4, x : Float, y : Float) -> Float {
  let p = m.transform_vec4({ x, y, z: 0.0, w: 1.0 })
  let iw : Float = if p.w.abs() > 0.0000001 { 1.0 / p.w } else { 0.0 }
  p.z * iw
}

/// 内部：CSS 图层裁剪用顶点（本地 x,y + uv + 齐次 w）。
priv struct CssVert {
  lx : Float
  ly : Float
  u : Float
  v : Float
  w : Float
}

/// 内部：线性插值 CSS 裁剪顶点。
fn css_lerp_vert(a : CssVert, b : CssVert, t : Float) -> CssVert {
  let it : Float = 1.0 - t
  {
    lx: a.lx * it + b.lx * t,
    ly: a.ly * it + b.ly * t,
    u: a.u * it + b.u * t,
    v: a.v * it + b.v * t,
    w: a.w * it + b.w * t,
  }
}

/// 内部：把 CSS 本地顶点投影成 RasterVertex（屏幕坐标相对画布；z-buffer 用 z'/w' 映射）。
fn css_raster_vert(m : Mat4, x : Float, y : Float, z : Float, u : Float, v : Float) -> @render.RasterVertex {
  let p = m.transform_vec4({ x, y, z, w: 1.0 })
  let iw : Float = if p.w.abs() > 0.0000001 { 1.0 / p.w } else { 0.000001 }
  let rv = @render.RasterVertex::new()
  rv.x = p.x * iw
  rv.y = p.y * iw
  // CSS z 朝观察者为正；映射到 z-buffer 的 0..1（越近越小）
  let zc = p.z * iw
  rv.z = ((0.5 : Float) - zc * 0.25).clamp(min=0.001, max=0.999)
  rv.inv_w = iw
  rv.u = u
  rv.v = v
  rv.nx = 0.0
  rv.ny = 0.0
  rv.nz = 1.0
  rv.wx = 0.0
  rv.wy = 0.0
  rv.wz = 0.0
  rv
}

/// 渲染一个带 CSS 3D 变换的 2D 图层（图片/贴图；透视校正纹理四边形）。
/// - `image`：图层内容（RGBA8；通常是元素渲染结果或图片）。
/// - 坐标参数同 `css_layer_matrix`；`vp` 限定绘制区域（避免覆盖组件外像素），传整张画布即可。
/// - 支持透视近平面裁剪（w' <= eps 的角被裁掉），支持 alpha 混合；无光照（纯 2D 图层）。
/// - 返回 RenderStats（三角形/像素计数）。
pub fn render_css_image_layer(
  canvas : @render.Canvas,
  image : @render.Image,
  vp : @render.Viewport,
  x : Float,
  y : Float,
  w : Float,
  h : Float,
  transform : Mat4,
  perspective : Float,
  persp_origin_x : Float,
  persp_origin_y : Float,
  origin_x : Float,
  origin_y : Float,
) -> RenderStats {
  render_css_image_layer_z(canvas, image, vp, x, y, w, h, transform, perspective, persp_origin_x, persp_origin_y, origin_x, origin_y, 0.0)
}

pub fn render_css_image_layer_z(
  canvas : @render.Canvas,
  image : @render.Image,
  vp : @render.Viewport,
  x : Float,
  y : Float,
  w : Float,
  h : Float,
  transform : Mat4,
  perspective : Float,
  persp_origin_x : Float,
  persp_origin_y : Float,
  origin_x : Float,
  origin_y : Float,
  origin_z : Float,
) -> RenderStats {
  let empty = {
    tris_submitted: 0,
    tris_culled: 0,
    tris_rasterized: 0,
    pixels_shaded: 0,
    pixels_covered: 0,
    pixels_blended: 0,
  }
  if vp.w <= 0 || vp.h <= 0 || w <= 0.0 || h <= 0.0 {
    return empty
  }
  let m = css_layer_matrix_z(
    x,
    y,
    w,
    h,
    transform,
    perspective,
    persp_origin_x,
    persp_origin_y,
    origin_x,
    origin_y,
    origin_z,
  )
  // 四角本地坐标与齐次 w（w 对本地 x,y 是仿射的，用于裁剪）
  let cs : Array[CssVert] = []
  let eps : Float = 0.5
  let mut all_front = true
  let mut i = 0
  while i < 4 {
    let lx : Float = if i == 0 || i == 3 { 0.0 } else { w }
    let ly : Float = if i < 2 { 0.0 } else { h }
    let p = m.transform_vec4({ x: lx, y: ly, z: 0.0, w: 1.0 })
    cs.push({ lx, ly, u: lx / w, v: ly / h, w: p.w })
    if p.w <= eps {
      all_front = false
    }
    i += 1
  }
  // 近平面裁剪多边形（本地坐标按 w>=eps 裁剪）
  let poly : Array[CssVert] = []
  if all_front {
    i = 0
    while i < 4 {
      poly.push(cs[i])
      i += 1
    }
  } else {
    i = 0
    while i < 4 {
      let j = (i + 1) % 4
      let a = cs[i]
      let b = cs[j]
      if a.w >= eps {
        poly.push(a)
      }
      if (a.w >= eps) != (b.w >= eps) {
        let t : Float = (eps - a.w) / (b.w - a.w)
        poly.push(css_lerp_vert(a, b, t))
      }
      i += 1
    }
  }
  let np = poly.length()
  if np < 3 {
    return empty
  }
  canvas.push_clip(vp.x, vp.y, vp.w, vp.h)
  let rz = @render.Rasterizer::new(canvas, vp)
  rz.cull = false
  rz.wireframe = false
  let mat = @render.Material::textured(image, @render.Filter::Bilinear)
  mat.blend = true
  mat.depth_write = true
  mat.lit = false
  let r0 = css_raster_vert(m, poly[0].lx, poly[0].ly, 0.0, poly[0].u, poly[0].v)
  let mut k = 1
  while k + 1 < np {
    let r1 = css_raster_vert(m, poly[k].lx, poly[k].ly, 0.0, poly[k].u, poly[k].v)
    let r2 = css_raster_vert(m, poly[k + 1].lx, poly[k + 1].ly, 0.0, poly[k + 1].u, poly[k + 1].v)
    let _ = rz.draw_triangle(r0, r1, r2, mat)
    k += 1
  }
  let st = {
    tris_submitted: rz.tris_submitted,
    tris_culled: rz.tris_culled,
    tris_rasterized: rz.tris_rasterized,
    pixels_shaded: rz.pixels_shaded,
    pixels_covered: rz.pixels_covered,
    pixels_blended: rz.pixels_blended,
  }
  canvas.pop_clip()
  st
}
