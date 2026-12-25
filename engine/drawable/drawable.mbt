// drawable — HTML-in-Canvas（Chrome 157 转正口径）的纯几何与放置解析。
// 页面侧为声明式：`<canvas content="drawable">` + 直接子元素 `drawable` + `hn-draw`。
// 不依赖 DOM/绘制，可独立做 native 单测。

pub(all) struct DrawPlacement {
  dx : Float
  dy : Float
  dw : Float
  dh : Float
  sx : Float
  sy : Float
  sw : Float
  sh : Float
  has_src : Bool
  has_dest_size : Bool
}

/// 对应 drawElementImage 重载：
/// 2 参: dx dy；4 参: dx dy dw dh；
/// 6 参（源 rect，规格独立）：sx sy sw sh dx dy；8 参：sx sy sw sh dx dy dw dh。
/// 解析失败（个数不对、非数值、负尺寸、零源尺寸）返回 None。
pub fn parse_draw_placement(raw : String, src_w : Float, src_h : Float) -> DrawPlacement? {
  let parts : Array[String] = []
  for part in raw.trim().split(" ") {
    let s = part.trim().to_owned()
    if s != "" {
      parts.push(s)
    }
  }
  let vals : Array[Float] = []
  for s in parts {
    match parse_float_token(s) {
      Some(v) => vals.push(v)
      None => return None
    }
  }
  match vals.length() {
    2 => Some({
      dx: vals[0], dy: vals[1], dw: src_w, dh: src_h,
      sx: 0.0, sy: 0.0, sw: src_w, sh: src_h,
      has_src: false, has_dest_size: false,
    })
    4 => {
      if vals[2] <= 0.0 || vals[3] <= 0.0 { return None }
      Some({
        dx: vals[0], dy: vals[1], dw: vals[2], dh: vals[3],
        sx: 0.0, sy: 0.0, sw: src_w, sh: src_h,
        has_src: false, has_dest_size: true,
      })
    }
    6 => {
      if vals[2] <= 0.0 || vals[3] <= 0.0 { return None }
      Some({
        dx: vals[4], dy: vals[5], dw: vals[2], dh: vals[3],
        sx: vals[0], sy: vals[1], sw: vals[2], sh: vals[3],
        has_src: true, has_dest_size: false,
      })
    }
    8 => {
      if vals[2] <= 0.0 || vals[3] <= 0.0 || vals[6] <= 0.0 || vals[7] <= 0.0 {
        return None
      }
      Some({
        dx: vals[4], dy: vals[5], dw: vals[6], dh: vals[7],
        sx: vals[0], sy: vals[1], sw: vals[2], sh: vals[3],
        has_src: true, has_dest_size: true,
      })
    }
    _ => None
  }
}

fn parse_float_token(s : String) -> Float? {
  if s.is_empty() { return None }
  // 通过 split('.') 手动解析，避免不同 target 对 @string.to_float 行为差异。
  let chars : Array[Int] = []
  for ch in s {
    chars.push(ch.to_int())
  }
  let mut i = 0
  let mut neg = false
  if chars[0] == 45 || chars[0] == 43 {
    neg = chars[0] == 45
    i = 1
  }
  let mut ip = 0
  let mut any = false
  while i < chars.length() && chars[i] >= 48 && chars[i] <= 57 {
    ip = ip * 10 + (chars[i] - 48)
    any = true
    i += 1
  }
  let mut fp = 0.0
  let mut scale = 0.1
  if i < chars.length() && chars[i] == 46 {
    i += 1
    while i < chars.length() && chars[i] >= 48 && chars[i] <= 57 {
      fp = fp + (chars[i] - 48).to_double() * scale
      scale = scale * 0.1
      any = true
      i += 1
    }
  }
  if !any || i != chars.length() { return None }
  let v = Float::from_double(ip.to_double() + fp)
  Some(if neg { -v } else { v })
}

/// 2D 仿射变换矩阵：`x' = a*x + c*y + tx`，`y' = b*x + d*y + ty`。
/// 用 [a, b, c, d, tx, ty] 存储（与 SVG/DOMMatrix 2D 顺序一致）。
pub(all) struct Affine2D {
  a : Float
  b : Float
  c : Float
  d : Float
  tx : Float
  ty : Float
}

pub fn affine_identity() -> Affine2D {
  { a: 1.0, b: 0.0, c: 0.0, d: 1.0, tx: 0.0, ty: 0.0 }
}

/// 平移 + 缩放：把子树局部坐标 (lx, ly) 映射到屏幕 `(dx + (lx - src_x) * dw / sw, ...)`。
/// 支持剪切/旋转组合时可经 `concat` 组合。
pub fn affine_translate_scale(
  dx : Float,
  dy : Float,
  sx_scale : Float,
  sy_scale : Float,
  ox : Float,
  oy : Float,
) -> Affine2D {
  { a: sx_scale, b: 0.0, c: 0.0, d: sy_scale, tx: dx - ox * sx_scale, ty: dy - oy * sy_scale }
}

pub fn Affine2D::mul(self : Affine2D, other : Affine2D) -> Affine2D {
  // self ∘ other：先应用 other，再应用 self。
  {
    a: self.a * other.a + self.c * other.b,
    b: self.b * other.a + self.d * other.b,
    c: self.a * other.c + self.c * other.d,
    d: self.b * other.c + self.d * other.d,
    tx: self.a * other.tx + self.c * other.ty + self.tx,
    ty: self.b * other.tx + self.d * other.ty + self.ty,
  }
}

pub fn Affine2D::apply(self : Affine2D, x : Float, y : Float) -> (Float, Float) {
  (self.a * x + self.c * y + self.tx, self.b * x + self.d * y + self.ty)
}

pub fn Affine2D::inverse(self : Affine2D) -> Affine2D? {
  let det = self.a * self.d - self.b * self.c
  if det > -0.000001 && det < 0.000001 { return None }
  let inv : Float = 1.0 / det
  let a = self.d * inv
  let b = -self.b * inv
  let c = -self.c * inv
  let d = self.a * inv
  Some({
    a,
    b,
    c,
    d,
    tx: -(a * self.tx + c * self.ty),
    ty: -(b * self.tx + d * self.ty),
  })
}

pub(all) struct PlacedBox {
  node : Int
  /// 源窗口在子树局部坐标系里的范围 [local_x0, local_x1) × [local_y0, local_y1)。
  local_x0 : Float
  local_y0 : Float
  local_x1 : Float
  local_y1 : Float
  /// 子树局部坐标 → 屏幕坐标的 2D 变换（含源起点平移与目标缩放）。
  transform : Affine2D
}

/// 判断屏幕坐标 (x,y) 是否落在放置盒内（2D 逆变换后落在源窗口内）。
pub fn PlacedBox::contains_screen(self : PlacedBox, x : Int, y : Int) -> Bool {
  let m = match self.transform.inverse() {
    Some(inv) => inv
    None => return false
  }
  let (lx, ly) = m.apply(Float::from_int(x), Float::from_int(y))
  lx >= self.local_x0 && lx < self.local_x1 &&
    ly >= self.local_y0 && ly < self.local_y1
}

/// 将屏幕坐标换算为子树局部 CSS 坐标（供 hit_test / 鼠标事件用）。
pub fn PlacedBox::screen_to_local(self : PlacedBox, x : Int, y : Int) -> (Float, Float)? {
  match self.transform.inverse() {
    Some(inv) => Some(inv.apply(Float::from_int(x), Float::from_int(y)))
    None => None
  }
}

/// 由放置参数构造正变换（源窗口 (sx,sy) 映射到目标左上角 (dx,dy)）。
pub fn DrawPlacement::to_affine(self : DrawPlacement) -> Affine2D {
  affine_translate_scale(self.dx, self.dy, self.dw / self.sw, self.dh / self.sh, self.sx, self.sy)
}
