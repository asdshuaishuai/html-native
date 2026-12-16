// hn/engine/render — RGBA8 color + image basics.
//
// 口径（全引擎统一）：
// - 颜色通道 0..255；alpha 0..255，**非预乘**（straight alpha）。
// - Image / Canvas 像素布局：RGBA8，行主序，stride = width * 4；行 0 在顶部（y 向下）。
// - 纹理 UV：u 向右、v 向下，(0,0) = 图像左上角；u/v 超出 [0,1] 时 clamp 到边缘。

/// 内部：Int → Float（f32）。
fn to_f(v : Int) -> Float {
  Float::from_int(v)
}

/// RGBA 颜色（0..255，非预乘）。
pub(all) struct Color {
  r : Int
  g : Int
  b : Int
  a : Int
}

/// 不透明颜色。
pub fn rgb(r : Int, g : Int, b : Int) -> Color {
  { r: clamp8(r), g: clamp8(g), b: clamp8(b), a: 255 }
}

/// 带 alpha 的颜色。
pub fn rgba(r : Int, g : Int, b : Int, a : Int) -> Color {
  { r: clamp8(r), g: clamp8(g), b: clamp8(b), a: clamp8(a) }
}

/// 0xRRGGBB → 不透明颜色。
pub fn hex(v : Int) -> Color {
  { r: (v >> 16) & 0xFF, g: (v >> 8) & 0xFF, b: v & 0xFF, a: 255 }
}

/// 黑色（全透明）。
pub fn transparent() -> Color {
  { r: 0, g: 0, b: 0, a: 0 }
}

/// 返回替换 alpha 后的颜色。
pub fn Color::with_alpha(self : Color, a : Int) -> Color {
  { r: self.r, g: self.g, b: self.b, a: clamp8(a) }
}

/// RGB 按系数缩放（alpha 不变）。
pub fn Color::scale(self : Color, f : Float) -> Color {
  {
    r: clamp_u8(to_f(self.r) * f),
    g: clamp_u8(to_f(self.g) * f),
    b: clamp_u8(to_f(self.b) * f),
    a: self.a,
  }
}

/// 线性混合两个颜色（t=0 → a，t=1 → b）。
pub fn Color::mix(a : Color, b : Color, t : Float) -> Color {
  let tt = t.clamp(min=0.0, max=1.0)
  {
    r: clamp_u8(to_f(a.r) + to_f(b.r - a.r) * tt),
    g: clamp_u8(to_f(a.g) + to_f(b.g - a.g) * tt),
    b: clamp_u8(to_f(a.b) + to_f(b.b - a.b) * tt),
    a: clamp_u8(to_f(a.a) + to_f(b.a - a.a) * tt),
  }
}

/// 内部：Int → 0..255。
fn clamp8(v : Int) -> Int {
  if v < 0 {
    0
  } else if v > 255 {
    255
  } else {
    v
  }
}

/// 内部：Float → 0..255（四舍五入）。
pub fn clamp_u8(v : Float) -> Int {
  let x = v + 0.5
  if x <= 0.0 {
    0
  } else if x >= 255.0 {
    255
  } else {
    x.to_int()
  }
}

/// 纹理采样过滤方式。
pub(all) enum Filter {
  Nearest
  Bilinear
}

/// RGBA8 图像 / 纹理（非预乘，行主序，RGBA 交错）。
pub(all) struct Image {
  width : Int
  height : Int
  pixels : FixedArray[Byte]
}

/// 新建纯色图像。
pub fn Image::new(width : Int, height : Int, color : Color) -> Image {
  let w = if width < 0 { 0 } else { width }
  let h = if height < 0 { 0 } else { height }
  let px : FixedArray[Byte] = FixedArray::make(w * h * 4, b'\x00')
  let r = color.r.to_byte()
  let g = color.g.to_byte()
  let b = color.b.to_byte()
  let a = color.a.to_byte()
  let mut i = 0
  let n = w * h
  while i < n {
    let o = i * 4
    px[o] = r
    px[o + 1] = g
    px[o + 2] = b
    px[o + 3] = a
    i += 1
  }
  { width: w, height: h, pixels: px }
}

/// 从外部 RGBA8 字节构造图像（复用数组，不拷贝）。
pub fn Image::from_rgba(width : Int, height : Int, pixels : FixedArray[Byte]) -> Image {
  { width, height, pixels }
}

/// 读像素（越界 clamp）。
pub fn Image::get_pixel(self : Image, x : Int, y : Int) -> Color {
  if self.width <= 0 || self.height <= 0 {
    return transparent()
  }
  let xx = x.clamp(min=0, max=self.width - 1)
  let yy = y.clamp(min=0, max=self.height - 1)
  let i = (yy * self.width + xx) * 4
  {
    r: self.pixels[i].to_int(),
    g: self.pixels[i + 1].to_int(),
    b: self.pixels[i + 2].to_int(),
    a: self.pixels[i + 3].to_int(),
  }
}

/// 写像素（越界忽略）。
pub fn Image::set_pixel(self : Image, x : Int, y : Int, color : Color) -> Unit {
  if x < 0 || y < 0 || x >= self.width || y >= self.height {
    return
  }
  let i = (y * self.width + x) * 4
  self.pixels[i] = color.r.to_byte()
  self.pixels[i + 1] = color.g.to_byte()
  self.pixels[i + 2] = color.b.to_byte()
  self.pixels[i + 3] = color.a.to_byte()
}

/// 最近邻采样。u/v ∈ [0,1]，原点左上，clamp。
pub fn Image::sample_nearest(self : Image, u : Float, v : Float) -> Color {
  if self.width <= 0 || self.height <= 0 {
    return transparent()
  }
  let w = self.width
  let h = self.height
  let xi = (u * to_f(w)).to_int().clamp(min=0, max=w - 1)
  let yi = (v * to_f(h)).to_int().clamp(min=0, max=h - 1)
  let i = (yi * w + xi) * 4
  {
    r: self.pixels[i].to_int(),
    g: self.pixels[i + 1].to_int(),
    b: self.pixels[i + 2].to_int(),
    a: self.pixels[i + 3].to_int(),
  }
}

/// 双线性采样（8.8 定点整数运算；RGBA 分别插值，非预乘；透明边缘不做颜色去污）。
/// UV 原点左上；越界 clamp；u/v ∈ [0,1]。
pub fn Image::sample_bilinear(self : Image, u : Float, v : Float) -> Color {
  let w = self.width
  let h = self.height
  if w <= 0 || h <= 0 {
    return transparent()
  }
  let uu = u.clamp(min=0.0, max=1.0)
  let vv = v.clamp(min=0.0, max=1.0)
  // 定点：xf = u*w*256 - 128（texel 中心），x0 = xf>>8，fx = xf&255
  let xf = (uu * to_f(w) * 256.0).to_int() - 128
  let yf = (vv * to_f(h) * 256.0).to_int() - 128
  let x0 = xf >> 8
  let y0 = yf >> 8
  let fx = xf & 255
  let fy = yf & 255
  let xa = x0.clamp(min=0, max=w - 1)
  let xb = (x0 + 1).clamp(min=0, max=w - 1)
  let ya = y0.clamp(min=0, max=h - 1)
  let yb = (y0 + 1).clamp(min=0, max=h - 1)
  let i00 = (ya * w + xa) * 4
  let i10 = (ya * w + xb) * 4
  let i01 = (yb * w + xa) * 4
  let i11 = (yb * w + xb) * 4
  let px = self.pixels
  let ifx = 256 - fx
  let ify = 256 - fy
  let r0 = px[i00].to_int() * ifx + px[i10].to_int() * fx
  let r1 = px[i01].to_int() * ifx + px[i11].to_int() * fx
  let g0 = px[i00 + 1].to_int() * ifx + px[i10 + 1].to_int() * fx
  let g1 = px[i01 + 1].to_int() * ifx + px[i11 + 1].to_int() * fx
  let b0 = px[i00 + 2].to_int() * ifx + px[i10 + 2].to_int() * fx
  let b1 = px[i01 + 2].to_int() * ifx + px[i11 + 2].to_int() * fx
  let a0 = px[i00 + 3].to_int() * ifx + px[i10 + 3].to_int() * fx
  let a1 = px[i01 + 3].to_int() * ifx + px[i11 + 3].to_int() * fx
  let r = (r0 * ify + r1 * fy + 32768) >> 16
  let g = (g0 * ify + g1 * fy + 32768) >> 16
  let b = (b0 * ify + b1 * fy + 32768) >> 16
  let a = (a0 * ify + a1 * fy + 32768) >> 16
  {
    r: r.clamp(min=0, max=255),
    g: g.clamp(min=0, max=255),
    b: b.clamp(min=0, max=255),
    a: a.clamp(min=0, max=255),
  }
}

/// 按过滤方式采样。
pub fn Image::sample(self : Image, u : Float, v : Float, filter : Filter) -> Color {
  match filter {
    Nearest => self.sample_nearest(u, v)
    Bilinear => self.sample_bilinear(u, v)
  }
}
