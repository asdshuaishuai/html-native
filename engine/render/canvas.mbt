// hn/engine/render — RGBA8 canvas + 2D software primitives.
//
// 设计约定：
// - Canvas 像素是 RGBA8 非预乘、行主序（`pixels[(y*width+x)*4 .. +4]`），行 0 在顶部。
// - 所有 2D 绘制都遵守当前 clip 矩形（`push_clip`/`pop_clip`）；所有带 alpha 的绘制都做
//   straight-alpha over 混合。
// - 坐标：x 向右、y 向下，单位为像素；整数像素格 [x, x+w) × [y, y+h)。
// - 3D 场景/伪 3D 组件使用 `Viewport` 指定画布内矩形区域（可由布局模块给出）。

/// 画布内矩形区域（像素坐标）。3D 场景/组件渲染到该区域，不触碰区域外像素。
pub(all) struct Viewport {
  x : Int
  y : Int
  w : Int
  h : Int
}

/// 构造视口（画布内的 x,y,w,h）。
pub fn Viewport::new(x : Int, y : Int, w : Int, h : Int) -> Viewport {
  { x, y, w, h }
}

/// 整张画布大小的视口。
pub fn Viewport::full(w : Int, h : Int) -> Viewport {
  { x: 0, y: 0, w, h }
}

/// 保存的裁剪矩形（内部）。
pub(all) struct ClipRect {
  x0 : Int
  y0 : Int
  x1 : Int
  y1 : Int
}

/// RGBA8 画布。`pixels` 可直接交给宿主（`hn:os/frame.present` 的 rgba_ptr/rgba_len）。
pub(all) struct Canvas {
  width : Int
  height : Int
  pixels : FixedArray[Byte]
  mut clip_x0 : Int
  mut clip_y0 : Int
  mut clip_x1 : Int
  mut clip_y1 : Int
  clip_stack : Array[ClipRect]
}

/// 新建透明画布（全 0）。
pub fn Canvas::new(width : Int, height : Int) -> Canvas {
  let w = if width < 0 { 0 } else { width }
  let h = if height < 0 { 0 } else { height }
  {
    width: w,
    height: h,
    pixels: FixedArray::make(w * h * 4, b'\x00'),
    clip_x0: 0,
    clip_y0: 0,
    clip_x1: w,
    clip_y1: h,
    clip_stack: [],
  }
}

/// 内部：整像素混合（不检查 clip；调用方保证 x,y 在画布内）。
fn put_px(
  px : FixedArray[Byte],
  width : Int,
  x : Int,
  y : Int,
  r : Int,
  g : Int,
  b : Int,
  a : Int,
) -> Unit {
  if a <= 0 {
    return
  }
  let i = (y * width + x) * 4
  if a >= 255 {
    px[i] = r.to_byte()
    px[i + 1] = g.to_byte()
    px[i + 2] = b.to_byte()
    px[i + 3] = b'\xFF'
    return
  }
  let da = px[i + 3].to_int()
  if da == 0 {
    px[i] = r.to_byte()
    px[i + 1] = g.to_byte()
    px[i + 2] = b.to_byte()
    px[i + 3] = a.to_byte()
    return
  }
  let sa = to_f(a) / 255.0
  let inv : Float = 1.0 - sa
  if da == 255 {
    px[i] = clamp_u8(to_f(px[i].to_int()) * inv + to_f(r) * sa).to_byte()
    px[i + 1] = clamp_u8(to_f(px[i + 1].to_int()) * inv + to_f(g) * sa).to_byte()
    px[i + 2] = clamp_u8(to_f(px[i + 2].to_int()) * inv + to_f(b) * sa).to_byte()
    px[i + 3] = b'\xFF'
  } else {
    let dn = to_f(da) / 255.0
    let oa = sa + dn * inv
    let inv_oa : Float = 1.0 / oa
    let or = (to_f(r) * sa + to_f(px[i].to_int()) * dn * inv) * inv_oa
    let og = (to_f(g) * sa + to_f(px[i + 1].to_int()) * dn * inv) * inv_oa
    let ob = (to_f(b) * sa + to_f(px[i + 2].to_int()) * dn * inv) * inv_oa
    px[i] = clamp_u8(or).to_byte()
    px[i + 1] = clamp_u8(og).to_byte()
    px[i + 2] = clamp_u8(ob).to_byte()
    px[i + 3] = clamp_u8(oa * 255.0).to_byte()
  }
}

/// 内部：clip 内混合一个像素（越界/clip 外忽略）。
fn blend_px(canvas : Canvas, x : Int, y : Int, c : Color) -> Unit {
  if x < canvas.clip_x0 || x >= canvas.clip_x1 || y < canvas.clip_y0 || y >= canvas.clip_y1 {
    return
  }
  put_px(canvas.pixels, canvas.width, x, y, c.r, c.g, c.b, c.a)
}

/// 整张画布清为指定颜色（不混合、不受 clip 影响；重置 clip 到全画布）。
pub fn Canvas::clear(self : Canvas, c : Color) -> Unit {
  let r = c.r.to_byte()
  let g = c.g.to_byte()
  let b = c.b.to_byte()
  let a = c.a.to_byte()
  let px = self.pixels
  let n = self.width * self.height
  let mut i = 0
  while i < n {
    let o = i * 4
    px[o] = r
    px[o + 1] = g
    px[o + 2] = b
    px[o + 3] = a
    i += 1
  }
  self.clip_x0 = 0
  self.clip_y0 = 0
  self.clip_x1 = self.width
  self.clip_y1 = self.height
  self.clip_stack.clear()
}

/// 把矩形区域直接写成指定颜色（不混合；用于场景背景清屏，clamp 到画布）。
pub fn Canvas::clear_rect(self : Canvas, x : Int, y : Int, w : Int, h : Int, c : Color) -> Unit {
  let x0 = x.max(0)
  let y0 = y.max(0)
  let x1 = (x + w).min(self.width)
  let y1 = (y + h).min(self.height)
  let r = c.r.to_byte()
  let g = c.g.to_byte()
  let b = c.b.to_byte()
  let a = c.a.to_byte()
  let mut yy = y0
  while yy < y1 {
    let mut xx = x0
    while xx < x1 {
      let i = (yy * self.width + xx) * 4
      self.pixels[i] = r
      self.pixels[i + 1] = g
      self.pixels[i + 2] = b
      self.pixels[i + 3] = a
      xx += 1
    }
    yy += 1
  }
}

/// 填充矩形（alpha 混合，遵守 clip）。
pub fn Canvas::fill_rect(
  self : Canvas,
  x : Int,
  y : Int,
  w : Int,
  h : Int,
  c : Color,
) -> Unit {
  if w <= 0 || h <= 0 || c.a <= 0 {
    return
  }
  let x0 = x.max(self.clip_x0)
  let y0 = y.max(self.clip_y0)
  let x1 = (x + w).min(self.clip_x1)
  let y1 = (y + h).min(self.clip_y1)
  if x0 >= x1 || y0 >= y1 {
    return
  }
  let px = self.pixels
  let width = self.width
  // 不透明快路径：直接按字节写（页面/面板底色等大矩形的主路径）。
  if c.a >= 255 {
    let r = c.r.to_byte()
    let g = c.g.to_byte()
    let b = c.b.to_byte()
    let mut yy = y0
    while yy < y1 {
      let mut o = (yy * width + x0) * 4
      let mut xx = x0
      while xx < x1 {
        px[o] = r
        px[o + 1] = g
        px[o + 2] = b
        px[o + 3] = b'\xFF'
        o += 4
        xx += 1
      }
      yy += 1
    }
    return
  }
  let mut yy = y0
  while yy < y1 {
    let mut xx = x0
    while xx < x1 {
      put_px(px, width, xx, yy, c.r, c.g, c.b, c.a)
      xx += 1
    }
    yy += 1
  }
}

/// 内部：圆角矩形有符号距离（<0 在内部，>0 在外部）。
pub fn sdf_round_rect(
  px : Float,
  py : Float,
  cx : Float,
  cy : Float,
  hw : Float,
  hh : Float,
  r : Float,
) -> Float {
  let rr = r.clamp(min=0.0, max=hw.min(hh))
  let qx = (px - cx).abs() - (hw - rr)
  let qy = (py - cy).abs() - (hh - rr)
  // 内部（含边带）无需 sqrt：qx<=0 且 qy<=0 时 outside=0
  if qx <= 0.0 && qy <= 0.0 {
    qx.max(qy) - rr
  } else {
    let ox = qx.max(0.0)
    let oy = qy.max(0.0)
    let outside = (ox * ox + oy * oy).sqrt()
    let inside = qx.max(qy).min(0.0)
    outside + inside - rr
  }
}

/// 圆角矩形填充（SDF 解析覆盖率抗锯齿；Float 坐标，像素中心采样）。
/// 半径自动 clamp 到短边一半。fill_color 的 alpha 与覆盖率相乘。
pub fn Canvas::fill_round_rect(
  self : Canvas,
  x : Float,
  y : Float,
  w : Float,
  h : Float,
  radius : Float,
  c : Color,
) -> Unit {
  if w <= 0.0 || h <= 0.0 || c.a <= 0 {
    return
  }
  let cx = x + w * 0.5
  let cy = y + h * 0.5
  let hw = w * 0.5
  let hh = h * 0.5
  let bx0 = (x - 1.0).floor().to_int().max(self.clip_x0)
  let by0 = (y - 1.0).floor().to_int().max(self.clip_y0)
  let bx1 = (x + w + 1.0).ceil().to_int().min(self.clip_x1)
  let by1 = (y + h + 1.0).ceil().to_int().min(self.clip_y1)
  if bx0 >= bx1 || by0 >= by1 {
    return
  }
  let px = self.pixels
  let width = self.width
  // 不透明快路径：每行按解析内缩量填中间整段（整数字节写），仅左右边带逐像素 SDF 抗锯齿。
  if c.a >= 255 {
    let rr : Float = radius.max(0.0).min(hw.min(hh))
    let rb = c.r.to_byte()
    let gb = c.g.to_byte()
    let bb = c.b.to_byte()
    let mut yy = by0
    while yy < by1 {
      let py = to_f(yy) + 0.5
      let mut inset : Float = 0.0
      if rr > 0.0 {
        let dy_top = (y + rr) - py
        let dy_bot = py - (y + h - rr)
        let dy = dy_top.max(dy_bot).max(0.0)
        if dy > 0.0 && dy < rr {
          let t = rr * rr - dy * dy
          if t > 0.0 {
            inset = rr - t.sqrt()
          } else {
            inset = rr
          }
        }
      }
      let i0 = (x + inset).ceil().to_int().max(bx0)
      let i1 = (x + w - inset).floor().to_int().min(bx1)
      let has_span = i0 < i1
      if has_span {
        let mut o = (yy * width + i0) * 4
        let mut xx = i0
        while xx < i1 {
          px[o] = rb
          px[o + 1] = gb
          px[o + 2] = bb
          px[o + 3] = b'\xFF'
          o += 4
          xx += 1
        }
      }
      // 左右边带（或整行，若无内段）用 SDF 抗锯齿
      let e0 = if has_span { bx0 } else { bx0 }
      let e1 = if has_span { i0 } else { bx1 }
      if e0 < e1 {
        let mut xx = e0
        while xx < e1 {
          let pxf = to_f(xx) + 0.5
          let d = sdf_round_rect(pxf, py, cx, cy, hw, hh, radius)
          let cov : Float = ((0.5 : Float) - d).clamp(min=0.0, max=1.0)
          if cov > 0.0 {
            let a = clamp_u8(to_f(c.a) * cov)
            if a > 0 {
              put_px(px, width, xx, yy, c.r, c.g, c.b, a)
            }
          }
          xx += 1
        }
      }
      let f0 = if has_span { i1 } else { bx1 }
      let mut xx = f0
      while xx < bx1 {
        let pxf = to_f(xx) + 0.5
        let d = sdf_round_rect(pxf, py, cx, cy, hw, hh, radius)
        let cov : Float = ((0.5 : Float) - d).clamp(min=0.0, max=1.0)
        if cov > 0.0 {
          let a = clamp_u8(to_f(c.a) * cov)
          if a > 0 {
            put_px(px, width, xx, yy, c.r, c.g, c.b, a)
          }
        }
        xx += 1
      }
      yy += 1
    }
    return
  }
  let mut yy = by0
  while yy < by1 {
    let py = to_f(yy) + 0.5
    let mut xx = bx0
    while xx < bx1 {
      let pxf = to_f(xx) + 0.5
      let d = sdf_round_rect(pxf, py, cx, cy, hw, hh, radius)
      let cov : Float = ((0.5 : Float) - d).clamp(min=0.0, max=1.0)
      if cov > 0.0 {
        let a = clamp_u8(to_f(c.a) * cov)
        if a > 0 {
          put_px(px, width, xx, yy, c.r, c.g, c.b, a)
        }
      }
      xx += 1
    }
    yy += 1
  }
}

/// 圆角矩形描边（SDF ring；thickness 为线宽，居中于边界）。
pub fn Canvas::stroke_round_rect(
  self : Canvas,
  x : Float,
  y : Float,
  w : Float,
  h : Float,
  radius : Float,
  thickness : Float,
  c : Color,
) -> Unit {
  if w <= 0.0 || h <= 0.0 || thickness <= 0.0 || c.a <= 0 {
    return
  }
  let cx = x + w * 0.5
  let cy = y + h * 0.5
  let hw = w * 0.5
  let hh = h * 0.5
  let half_t = thickness * 0.5
  let bx0 = (x - half_t - 1.0).floor().to_int().max(self.clip_x0)
  let by0 = (y - half_t - 1.0).floor().to_int().max(self.clip_y0)
  let bx1 = (x + w + half_t + 1.0).ceil().to_int().min(self.clip_x1)
  let by1 = (y + h + half_t + 1.0).ceil().to_int().min(self.clip_y1)
  if bx0 >= bx1 || by0 >= by1 {
    return
  }
  let px = self.pixels
  let width = self.width
  let mut yy = by0
  while yy < by1 {
    let py = to_f(yy) + 0.5
    let mut xx = bx0
    while xx < bx1 {
      let pxf = to_f(xx) + 0.5
      let d = sdf_round_rect(pxf, py, cx, cy, hw, hh, radius)
      let cov : Float = ((0.5 : Float) - (d.abs() - half_t)).clamp(min=0.0, max=1.0)
      if cov > 0.0 {
        let a = clamp_u8(to_f(c.a) * cov)
        if a > 0 {
          put_px(px, width, xx, yy, c.r, c.g, c.b, a)
        }
      }
      xx += 1
    }
    yy += 1
  }
}

/// 圆形填充（SDF 抗锯齿）。
pub fn Canvas::fill_circle(
  self : Canvas,
  cx : Float,
  cy : Float,
  r : Float,
  c : Color,
) -> Unit {
  if r <= 0.0 || c.a <= 0 {
    return
  }
  let bx0 = (cx - r - 1.0).floor().to_int().max(self.clip_x0)
  let by0 = (cy - r - 1.0).floor().to_int().max(self.clip_y0)
  let bx1 = (cx + r + 1.0).ceil().to_int().min(self.clip_x1)
  let by1 = (cy + r + 1.0).ceil().to_int().min(self.clip_y1)
  if bx0 >= bx1 || by0 >= by1 {
    return
  }
  let px = self.pixels
  let width = self.width
  let mut yy = by0
  while yy < by1 {
    let dy = to_f(yy) + 0.5 - cy
    let mut xx = bx0
    while xx < bx1 {
      let dx = to_f(xx) + 0.5 - cx
      let d = (dx * dx + dy * dy).sqrt() - r
      let cov : Float = ((0.5 : Float) - d).clamp(min=0.0, max=1.0)
      if cov > 0.0 {
        let a = clamp_u8(to_f(c.a) * cov)
        if a > 0 {
          put_px(px, width, xx, yy, c.r, c.g, c.b, a)
        }
      }
      xx += 1
    }
    yy += 1
  }
}

/// 柔和圆角矩形（SDF 软边，模拟模糊阴影）：`blur` 为边缘衰减宽度（像素）。
/// `c.a` 为峰值 alpha；形状内部为满 alpha，外部按 smoothstep 在 blur 内衰减。
pub fn Canvas::fill_soft_round_rect(
  self : Canvas,
  x : Float,
  y : Float,
  w : Float,
  h : Float,
  radius : Float,
  c : Color,
  blur : Float,
) -> Unit {
  if w <= 0.0 || h <= 0.0 || c.a <= 0 {
    return
  }
  let b : Float = if blur < 0.5 { 0.5 } else { blur }
  let cx = x + w * 0.5
  let cy = y + h * 0.5
  let hw = w * 0.5
  let hh = h * 0.5
  let bx0 = (x - b - 1.0).floor().to_int().max(self.clip_x0)
  let by0 = (y - b - 1.0).floor().to_int().max(self.clip_y0)
  let bx1 = (x + w + b + 1.0).ceil().to_int().min(self.clip_x1)
  let by1 = (y + h + b + 1.0).ceil().to_int().min(self.clip_y1)
  if bx0 >= bx1 || by0 >= by1 {
    return
  }
  let px = self.pixels
  let width = self.width
  let mut yy = by0
  while yy < by1 {
    let py = to_f(yy) + 0.5
    let mut xx = bx0
    while xx < bx1 {
      let pxf = to_f(xx) + 0.5
      let d = sdf_round_rect(pxf, py, cx, cy, hw, hh, radius)
      let t : Float = ((1.0 : Float) - d / b).clamp(min=0.0, max=1.0)
      let cov : Float = t * t * ((3.0 : Float) - (2.0 : Float) * t)
      if cov > 0.0 {
        let a = clamp_u8(to_f(c.a) * cov)
        if a > 0 {
          put_px(px, width, xx, yy, c.r, c.g, c.b, a)
        }
      }
      xx += 1
    }
    yy += 1
  }
}

/// 线性渐变填充矩形（CSS 角度约定：0deg 向上、90deg 向右、180deg 向下；两停靠点）。
pub fn Canvas::fill_linear_gradient(
  self : Canvas,
  x : Int,
  y : Int,
  w : Int,
  h : Int,
  c0 : Color,
  c1 : Color,
  angle_deg : Float,
) -> Unit {
  if w <= 0 || h <= 0 {
    return
  }
  let x0 = x.max(self.clip_x0)
  let y0 = y.max(self.clip_y0)
  let x1 = (x + w).min(self.clip_x1)
  let y1 = (y + h).min(self.clip_y1)
  if x0 >= x1 || y0 >= y1 {
    return
  }
  let rad = angle_deg * (3.141592653589793 / 180.0)
  let dx = @math.sinf(rad)
  let dy = -@math.cosf(rad)
  let cx = to_f(x) + to_f(w) * 0.5
  let cy = to_f(y) + to_f(h) * 0.5
  let grad_len = (to_f(w) * dx.abs() + to_f(h) * dy.abs()).max(0.0001)
  let px = self.pixels
  let width = self.width
  // 快路径：两端都不透明 → 直接按字节写，无 alpha 混合/逐像素 clamp（页面背景渐变的主路径）。
  if c0.a == 255 && c1.a == 255 {
    let inv : Float = (1.0 : Float) / grad_len
    let rx0 = to_f(c0.r)
    let gx0 = to_f(c0.g)
    let bx0 = to_f(c0.b)
    let dr = to_f(c1.r - c0.r)
    let dg = to_f(c1.g - c0.g)
    let db = to_f(c1.b - c0.b)
    let mut yy = y0
    let t_row0 : Float = (0.5 : Float) + ((to_f(x0) + (0.5 : Float) - cx) * dx + (to_f(yy) + (0.5 : Float) - cy) * dy) * inv
    let t_step_y = dy * inv
    let t_step_x = dx * inv
    let mut t_row = t_row0
    while yy < y1 {
      let mut t = t_row
      let mut xx = x0
      let mut o = (yy * width + x0) * 4
      while xx < x1 {
        let tc : Float = if t < (0.0 : Float) { (0.0 : Float) } else if t > (1.0 : Float) { (1.0 : Float) } else { t }
        px[o] = (rx0 + dr * tc + (0.5 : Float)).to_int().to_byte()
        px[o + 1] = (gx0 + dg * tc + (0.5 : Float)).to_int().to_byte()
        px[o + 2] = (bx0 + db * tc + (0.5 : Float)).to_int().to_byte()
        px[o + 3] = b'\xFF'
        t += t_step_x
        o += 4
        xx += 1
      }
      t_row += t_step_y
      yy += 1
    }
    return
  }
  let mut yy = y0
  while yy < y1 {
    let py = to_f(yy) + 0.5
    let mut xx = x0
    while xx < x1 {
      let pxf = to_f(xx) + 0.5
      let raw : Float = (0.5 : Float) + ((pxf - cx) * dx + (py - cy) * dy) / grad_len
      let t : Float = raw.clamp(min=0.0, max=1.0)
      let r = clamp_u8(to_f(c0.r) + to_f(c1.r - c0.r) * t)
      let g = clamp_u8(to_f(c0.g) + to_f(c1.g - c0.g) * t)
      let b = clamp_u8(to_f(c0.b) + to_f(c1.b - c0.b) * t)
      let a = clamp_u8(to_f(c0.a) + to_f(c1.a - c0.a) * t)
      if a > 0 {
        put_px(px, width, xx, yy, r, g, b, a)
      }
      xx += 1
    }
    yy += 1
  }
}

/// 多停靠点线性渐变（CSS 角度约定同 fill_linear_gradient）；positions 为 0..1 升序。
pub fn Canvas::fill_linear_gradient_stops(
  self : Canvas,
  x : Int,
  y : Int,
  w : Int,
  h : Int,
  colors : Array[Color],
  positions : Array[Float],
  angle_deg : Float,
) -> Unit {
  let n = colors.length()
  if n <= 0 || w <= 0 || h <= 0 {
    return
  }
  if n == 1 {
    self.fill_rect(x, y, w, h, colors[0])
    return
  }
  let x0 = x.max(self.clip_x0)
  let y0 = y.max(self.clip_y0)
  let x1 = (x + w).min(self.clip_x1)
  let y1 = (y + h).min(self.clip_y1)
  if x0 >= x1 || y0 >= y1 {
    return
  }
  let rad = angle_deg * (3.141592653589793 / 180.0)
  let dx = @math.sinf(rad)
  let dy = -@math.cosf(rad)
  let cx = to_f(x) + to_f(w) * (0.5 : Float)
  let cy = to_f(y) + to_f(h) * (0.5 : Float)
  let grad_len = (to_f(w) * dx.abs() + to_f(h) * dy.abs()).max((0.0001 : Float))
  let px = self.pixels
  let width = self.width
  let mut yy = y0
  while yy < y1 {
    let py = to_f(yy) + (0.5 : Float)
    let mut xx = x0
    while xx < x1 {
      let pxf = to_f(xx) + (0.5 : Float)
      let raw : Float = (0.5 : Float) + ((pxf - cx) * dx + (py - cy) * dy) / grad_len
      let t : Float = raw.clamp(min=0.0, max=1.0)
      // 找区间
      let mut k = 0
      while k + 1 < n - 1 && t > positions[k + 1] {
        k += 1
      }
      let p0 = positions[k]
      let p1 = positions[k + 1]
      let mut f : Float = if p1 > p0 { (t - p0) / (p1 - p0) } else { (1.0 : Float) }
      f = f.clamp(min=0.0, max=1.0)
      let c0 = colors[k]
      let c1 = colors[k + 1]
      let r = clamp_u8(to_f(c0.r) + to_f(c1.r - c0.r) * f)
      let g = clamp_u8(to_f(c0.g) + to_f(c1.g - c0.g) * f)
      let b = clamp_u8(to_f(c0.b) + to_f(c1.b - c0.b) * f)
      let a = clamp_u8(to_f(c0.a) + to_f(c1.a - c0.a) * f)
      if a > 0 {
        put_px(px, width, xx, yy, r, g, b, a)
      }
      xx += 1
    }
    yy += 1
  }
}

/// 内部：把图像源矩形（sx,sy,sw,sh，单位：源像素）缩放绘制到目标矩形。
fn blit_region(
  canvas : Canvas,
  img : Image,
  sx : Float,
  sy : Float,
  sw : Float,
  sh : Float,
  dx : Int,
  dy : Int,
  dw : Int,
  dh : Int,
  filter : Filter,
) -> Unit {
  if dw <= 0 || dh <= 0 || sw <= 0.0 || sh <= 0.0 || img.width <= 0 || img.height <= 0 {
    return
  }
  let x0 = dx.max(canvas.clip_x0)
  let y0 = dy.max(canvas.clip_y0)
  let x1 = (dx + dw).min(canvas.clip_x1)
  let y1 = (dy + dh).min(canvas.clip_y1)
  if x0 >= x1 || y0 >= y1 {
    return
  }
  let px = canvas.pixels
  let width = canvas.width
  let dwf = to_f(dw)
  let dhf = to_f(dh)
  let mut yy = y0
  while yy < y1 {
    let v = (to_f(yy - dy) + 0.5) / dhf
    let mut xx = x0
    while xx < x1 {
      let u = (to_f(xx - dx) + 0.5) / dwf
      let c = img.sample((sx + u * sw) / to_f(img.width), (sy + v * sh) / to_f(img.height), filter)
      if c.a > 0 {
        put_px(px, width, xx, yy, c.r, c.g, c.b, c.a)
      }
      xx += 1
    }
    yy += 1
  }
}

/// 图像绘制到矩形（整图缩放，alpha 混合，遵守 clip）。
pub fn Canvas::blit_image(
  self : Canvas,
  img : Image,
  dx : Int,
  dy : Int,
  dw : Int,
  dh : Int,
  filter : Filter,
) -> Unit {
  blit_region(self, img, 0.0, 0.0, to_f(img.width), to_f(img.height), dx, dy, dw, dh, filter)
}

/// 源矩形缩放绘制（对应 drawImage 的 9 参源裁剪重载；用于 HTML-in-Canvas 源窗口放置）。
pub fn Canvas::blit_source(
  self : Canvas,
  img : Image,
  sx : Float,
  sy : Float,
  sw : Float,
  sh : Float,
  dx : Int,
  dy : Int,
  dw : Int,
  dh : Int,
  filter : Filter,
) -> Unit {
  blit_region(self, img, sx, sy, sw, sh, dx, dy, dw, dh, filter)
}

/// 1:1 图像合成（源目标同尺寸、无缩放；源像素 0/255 快路径，部分 alpha 做 source-over；遵守 clip）。
pub fn Canvas::blit_image_1to1(self : Canvas, img : Image, dx : Int, dy : Int) -> Unit {
  if img.width <= 0 || img.height <= 0 {
    return
  }
  let x0 = dx.max(self.clip_x0)
  let y0 = dy.max(self.clip_y0)
  let x1 = (dx + img.width).min(self.clip_x1)
  let y1 = (dy + img.height).min(self.clip_y1)
  if x0 >= x1 || y0 >= y1 {
    return
  }
  let px = self.pixels
  let width = self.width
  let spx = img.pixels
  let sw = img.width
  let mut yy = y0
  while yy < y1 {
    let mut xx = x0
    while xx < x1 {
      let si = ((yy - dy) * sw + (xx - dx)) * 4
      let a = spx[si + 3].to_int()
      if a != 0 {
        let di = (yy * width + xx) * 4
        if a == 255 {
          px[di] = spx[si]
          px[di + 1] = spx[si + 1]
          px[di + 2] = spx[si + 2]
          px[di + 3] = b'\xFF'
        } else {
          let da = px[di + 3].to_int()
          if da == 0 {
            px[di] = spx[si]
            px[di + 1] = spx[si + 1]
            px[di + 2] = spx[si + 2]
            px[di + 3] = spx[si + 3]
          } else {
            let sa = to_f(a) / 255.0
            let inv : Float = 1.0 - sa
            if da == 255 {
              px[di] = clamp_u8(to_f(px[di].to_int()) * inv + to_f(spx[si].to_int()) * sa).to_byte()
              px[di + 1] = clamp_u8(to_f(px[di + 1].to_int()) * inv + to_f(spx[si + 1].to_int()) * sa).to_byte()
              px[di + 2] = clamp_u8(to_f(px[di + 2].to_int()) * inv + to_f(spx[si + 2].to_int()) * sa).to_byte()
              px[di + 3] = b'\xFF'
            } else {
              let da_s = to_f(da) / 255.0
              let oa = sa + da_s * inv
              if oa <= 0.0 {
                px[di + 3] = 0
              } else {
                let inv_oa : Float = 1.0 / oa
                px[di] = clamp_u8((to_f(spx[si].to_int()) * sa + to_f(px[di].to_int()) * da_s * inv) * inv_oa).to_byte()
                px[di + 1] = clamp_u8((to_f(spx[si + 1].to_int()) * sa + to_f(px[di + 1].to_int()) * da_s * inv) * inv_oa).to_byte()
                px[di + 2] = clamp_u8((to_f(spx[si + 2].to_int()) * sa + to_f(px[di + 2].to_int()) * da_s * inv) * inv_oa).to_byte()
                px[di + 3] = clamp_u8(oa * 255.0).to_byte()
              }
            }
          }
        }
      }
      xx += 1
    }
    yy += 1
  }
}

/// 1:1 直接拷贝图像像素（不混合；仅用于不透明缓存背景/不透明贴图；遵守 clip）。
pub fn Canvas::blit_image_copy(self : Canvas, img : Image, dx : Int, dy : Int) -> Unit {
  if img.width <= 0 || img.height <= 0 {
    return
  }
  let x0 = dx.max(self.clip_x0)
  let y0 = dy.max(self.clip_y0)
  let x1 = (dx + img.width).min(self.clip_x1)
  let y1 = (dy + img.height).min(self.clip_y1)
  if x0 >= x1 || y0 >= y1 {
    return
  }
  let n = x1 - x0
  let sx = x0 - dx
  // 整帧 1:1（页面背景缓存的主路径）→ 单次连续 blit，避免逐行调用。
  if x0 == 0 && y0 == 0 && x1 == self.width && y1 == self.height &&
      self.width == img.width && self.height == img.height && dx == 0 && dy == 0 {
    img.pixels.blit_to(self.pixels, len=self.width * self.height * 4)
    return
  }
  let mut yy = y0
  while yy < y1 {
    let srow = ((yy - dy) * img.width + sx) * 4
    let drow = (yy * self.width + x0) * 4
    img.pixels.blit_to(
      self.pixels,
      len=n * 4,
      src_offset=srow,
      dst_offset=drow,
    )
    yy += 1
  }
}

/// 图像 cover 填充矩形（保持宽高比、居中裁剪，类似 CSS `object-fit: cover`）。
pub fn Canvas::blit_image_cover(
  self : Canvas,
  img : Image,
  x : Int,
  y : Int,
  w : Int,
  h : Int,
  filter : Filter,
) -> Unit {
  if w <= 0 || h <= 0 || img.width <= 0 || img.height <= 0 {
    return
  }
  let iw = to_f(img.width)
  let ih = to_f(img.height)
  let target = to_f(w) / to_f(h)
  let src_ratio = iw / ih
  let mut sw = iw
  let mut sh = ih
  if src_ratio > target {
    sw = ih * target
  } else {
    sh = iw / target
  }
  let sx = (iw - sw) * 0.5
  let sy = (ih - sh) * 0.5
  blit_region(self, img, sx, sy, sw, sh, x, y, w, h, filter)
}

/// 推入裁剪矩形（与当前 clip 求交；坐标 clamp 到画布）。
pub fn Canvas::push_clip(self : Canvas, x : Int, y : Int, w : Int, h : Int) -> Unit {
  self.clip_stack.push({
    x0: self.clip_x0,
    y0: self.clip_y0,
    x1: self.clip_x1,
    y1: self.clip_y1,
  })
  let nx0 = x.max(self.clip_x0).min(self.width)
  let ny0 = y.max(self.clip_y0).min(self.height)
  let nx1 = (x + w).min(self.clip_x1).max(nx0)
  let ny1 = (y + h).min(self.clip_y1).max(ny0)
  self.clip_x0 = nx0
  self.clip_y0 = ny0
  self.clip_x1 = nx1
  self.clip_y1 = ny1
}

/// 弹出最近一次 `push_clip`。
pub fn Canvas::pop_clip(self : Canvas) -> Unit {
  let n = self.clip_stack.length()
  if n > 0 {
    let r = self.clip_stack[n - 1]
    let _ = self.clip_stack.pop()
    self.clip_x0 = r.x0
    self.clip_y0 = r.y0
    self.clip_x1 = r.x1
    self.clip_y1 = r.y1
  }
}

/// 重置裁剪到整张画布。
pub fn Canvas::reset_clip(self : Canvas) -> Unit {
  self.clip_x0 = 0
  self.clip_y0 = 0
  self.clip_x1 = self.width
  self.clip_y1 = self.height
  self.clip_stack.clear()
}

/// 画直线（DDA，1px，alpha 混合，遵守 clip；用于线框叠加）。
pub fn Canvas::draw_line(
  self : Canvas,
  x0 : Float,
  y0 : Float,
  x1 : Float,
  y1 : Float,
  c : Color,
) -> Unit {
  if c.a <= 0 {
    return
  }
  let dx = x1 - x0
  let dy = y1 - y0
  let steps = dx.abs().max(dy.abs()).ceil().to_int()
  if steps <= 0 {
    blend_px(self, x0.floor().to_int(), y0.floor().to_int(), c)
    return
  }
  let sx = dx / to_f(steps)
  let sy = dy / to_f(steps)
  let mut i = 0
  let mut x = x0
  let mut y = y0
  while i <= steps {
    blend_px(self, x.floor().to_int(), y.floor().to_int(), c)
    x += sx
    y += sy
    i += 1
  }
}

/// 读画布像素（越界返回透明）。
pub fn Canvas::get_pixel(self : Canvas, x : Int, y : Int) -> Color {
  if x < 0 || y < 0 || x >= self.width || y >= self.height {
    return transparent()
  }
  let i = (y * self.width + x) * 4
  {
    r: self.pixels[i].to_int(),
    g: self.pixels[i + 1].to_int(),
    b: self.pixels[i + 2].to_int(),
    a: self.pixels[i + 3].to_int(),
  }
}

/// 直接设置画布像素（不混合，越界忽略）。
pub fn Canvas::set_pixel(self : Canvas, x : Int, y : Int, c : Color) -> Unit {
  if x < 0 || y < 0 || x >= self.width || y >= self.height {
    return
  }
  let i = (y * self.width + x) * 4
  self.pixels[i] = c.r.to_byte()
  self.pixels[i + 1] = c.g.to_byte()
  self.pixels[i + 2] = c.b.to_byte()
  self.pixels[i + 3] = c.a.to_byte()
}

/// 拷贝画布为图像（可用于缓存图层/作纹理）。
pub fn Image::from_canvas(canvas : Canvas) -> Image {
  let n = canvas.width * canvas.height * 4
  let out : FixedArray[Byte] = FixedArray::make(n, b'\x00')
  let mut i = 0
  while i < n {
    out[i] = canvas.pixels[i]
    i += 1
  }
  { width: canvas.width, height: canvas.height, pixels: out }
}

/// 画布快照为图像。
pub fn Canvas::to_image(self : Canvas) -> Image {
  Image::from_canvas(self)
}

/// 用已有 RGBA8 像素缓冲包装成画布（共享数组，不拷贝；用于接入宿主/引擎帧缓冲）。
/// 调用方保证 `pixels.length() >= width * height * 4`。
pub fn Canvas::from_pixels(width : Int, height : Int, pixels : FixedArray[Byte]) -> Canvas {
  {
    width,
    height,
    pixels,
    clip_x0: 0,
    clip_y0: 0,
    clip_x1: width,
    clip_y1: height,
    clip_stack: [],
  }
}
