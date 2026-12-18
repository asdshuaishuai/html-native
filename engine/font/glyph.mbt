// engine/font — TrueType 简单字形解析 + 扫描线/超采样光栅（纯 wasm 文本栈第二步）。
// 仅 glyf 简单轮廓（numberOfContours >= 0）；复合字形/CFF 暂不支持（返回 None）。
// 坐标：字体单位 y 向上；输出 alpha 位图 y 向下，bearing_y 为基线以上高度（px）。

pub(all) struct RasterGlyph {
  width : Int
  height : Int
  bearing_x : Int
  bearing_y : Int
  advance : Int // px（四舍五入）
  alpha : Bytes // width*height，0..255
}

fn u8s(b : Bytes, o : Int) -> Int {
  if o < 0 || o >= b.length() { 0 } else { b[o].to_int() & 0xFF }
}

fn u16s(b : Bytes, o : Int) -> Int {
  (u8s(b, o) << 8) | u8s(b, o + 1)
}

fn i16s(b : Bytes, o : Int) -> Int {
  let v = u16s(b, o)
  if v >= 32768 { v - 65536 } else { v }
}

fn u32s(b : Bytes, o : Int) -> Int {
  (u8s(b, o) << 24) | (u8s(b, o + 1) << 16) | (u8s(b, o + 2) << 8) | u8s(b, o + 3)
}

pub(all) struct GlyphPoint {
  x : Float
  y : Float
  on : Bool
}

fn glyph_offset(f : Font, gid : Int) -> Int {
  let b = f.bytes
  if f.loca_off < 0 || f.glyf_off < 0 {
    return -1
  }
  if f.loca_long {
    let o = f.loca_off + gid * 4
    if o + 4 > b.length() { return -1 }
    let a = u32s(b, o)
    let e = u32s(b, o + 4)
    if e <= a { return -1 }
    let g = f.glyf_off + a
    if g + 10 > b.length() || f.glyf_off + e > b.length() { return -1 }
    g
  } else {
    let o = f.loca_off + gid * 2
    if o + 4 > b.length() { return -1 }
    let a = u16s(b, o) * 2
    let e = u16s(b, o + 2) * 2
    if e <= a { return -1 }
    let g = f.glyf_off + a
    if g + 10 > b.length() || f.glyf_off + e > b.length() { return -1 }
    g
  }
}

/// 解析 glyph 的轮廓点（字体单位）。复合字形/无轮廓返回 None。
pub fn Font::glyph_points(self : Font, cp : Int) -> Array[Array[GlyphPoint]]? {
  let gid = self.glyph_id(cp)
  if gid <= 0 || gid >= self.num_glyphs {
    return None
  }
  let b = self.bytes
  let off = glyph_offset(self, gid)
  if off < 0 {
    return None
  }
  let ncont = i16s(b, off)
  if ncont <= 0 || ncont > 64 {
    return None
  }
  let mut p = off + 10
  if p + ncont * 2 + 2 > b.length() {
    return None
  }
  let ends : Array[Int] = []
  for i = 0; i < ncont; i = i + 1 {
    ends.push(u16s(b, p + i * 2))
  }
  p += ncont * 2
  let npts = ends[ncont - 1] + 1
  if npts <= 0 || npts > 4096 {
    return None
  }
  let ilen = u16s(b, p)
  p += 2 + ilen
  if p > b.length() {
    return None
  }
  // flags
  let flags : Array[Int] = []
  while flags.length() < npts && p < b.length() {
    let fl = u8s(b, p)
    p += 1
    flags.push(fl)
    if (fl & 8) != 0 && p < b.length() {
      let rep = u8s(b, p)
      p += 1
      let mut r = 0
      while r < rep && flags.length() < npts {
        flags.push(fl)
        r += 1
      }
    }
  }
  if flags.length() < npts {
    return None
  }
  // x coords
  let xs : Array[Int] = []
  let mut x = 0
  for i = 0; i < npts; i = i + 1 {
    let fl = flags[i]
    if (fl & 2) != 0 {
      if p >= b.length() { return None }
      let dx = u8s(b, p)
      p += 1
      if (fl & 16) != 0 { x += dx } else { x -= dx }
    } else if (fl & 16) == 0 {
      if p + 2 > b.length() { return None }
      x += i16s(b, p)
      p += 2
    }
    xs.push(x)
  }
  // y coords
  let ys : Array[Int] = []
  let mut y = 0
  for i = 0; i < npts; i = i + 1 {
    let fl = flags[i]
    if (fl & 4) != 0 {
      if p >= b.length() { return None }
      let dy = u8s(b, p)
      p += 1
      if (fl & 32) != 0 { y += dy } else { y -= dy }
    } else if (fl & 32) == 0 {
      if p + 2 > b.length() { return None }
      y += i16s(b, p)
      p += 2
    }
    ys.push(y)
  }
  // 拆分 contours
  let out : Array[Array[GlyphPoint]] = []
  let mut start = 0
  for e in ends {
    let c : Array[GlyphPoint] = []
    let mut i = start
    while i <= e && i < npts {
      c.push({ x: Float::from_int(xs[i]), y: Float::from_int(ys[i]), on: (flags[i] & 1) != 0 })
      i += 1
    }
    out.push(c)
    start = e + 1
  }
  Some(out)
}

fn flatten_contour(c : Array[GlyphPoint]) -> Array[(Float, Float)] {
  // 简化：直接取轮廓点（含 off-curve 控制点）作折线并闭合；4×4 超采样下可接受。
  let out : Array[(Float, Float)] = []
  for p in c {
    out.push((p.x, p.y))
  }
  if out.length() > 0 {
    out.push(out[0])
  }
  out
}

fn winding(edges : Array[(Float, Float, Float, Float)], x : Float, y : Float) -> Int {
  let mut w = 0
  for e in edges {
    let (x0, y0, x1, y1) = e
    if y0 <= y {
      if y1 > y {
        let cross = (x1 - x0) * (y - y0) - (x - x0) * (y1 - y0)
        if cross > 0.0 {
          w += 1
        }
      }
    } else if y1 <= y {
      let cross = (x1 - x0) * (y - y0) - (x - x0) * (y1 - y0)
      if cross < 0.0 {
        w -= 1
      }
    }
  }
  w
}

/// 光栅化：4×4 超采样非零环绕；返回 alpha 位图与 bearing。
pub fn Font::raster_glyph(self : Font, cp : Int, size_px : Double) -> RasterGlyph? {
  let contours = match self.glyph_points(cp) {
    Some(c) => c
    None => return None
  }
  let scale : Float = Float::from_double(size_px / self.units_per_em.to_double())
  let mut minx : Float = 1.0e9
  let mut miny : Float = 1.0e9
  let mut maxx : Float = -1.0e9
  let mut maxy : Float = -1.0e9
  let edges : Array[(Float, Float, Float, Float)] = []
  for c in contours {
    let poly = flatten_contour(c)
    let m = poly.length()
    if m < 2 {
      continue
    }
    let mut i = 0
    while i < m - 1 {
      let (ax, ay) = poly[i]
      let (bx, by) = poly[i + 1]
      if ax < minx { minx = ax }
      if bx < minx { minx = bx }
      if ax > maxx { maxx = ax }
      if bx > maxx { maxx = bx }
      if ay < miny { miny = ay }
      if by < miny { miny = by }
      if ay > maxy { maxy = ay }
      if by > maxy { maxy = by }
      edges.push((ax, ay, bx, by))
      i += 1
    }
  }
  if edges.length() == 0 || maxx <= minx || maxy <= miny {
    return None
  }
  let bx0 = (minx * scale).floor().to_int()
  let by1 = (maxy * scale).ceil().to_int()
  let bx1 = (maxx * scale).ceil().to_int()
  let by0 = (miny * scale).floor().to_int()
  let w = bx1 - bx0
  let h = by1 - by0
  if w <= 0 || h <= 0 || w > 1024 || h > 1024 {
    return None
  }
  let alpha : Array[Byte] = []
  for yy = 0; yy < h; yy = yy + 1 {
    for xx = 0; xx < w; xx = xx + 1 {
      let mut cov = 0
      for sy = 0; sy < 4; sy = sy + 1 {
        let py = (Float::from_int(by0 + yy) + (Float::from_int(sy) + (0.5 : Float)) / (4.0 : Float)) / scale
        for sx = 0; sx < 4; sx = sx + 1 {
          let px = (Float::from_int(bx0 + xx) + (Float::from_int(sx) + (0.5 : Float)) / (4.0 : Float)) / scale
          if winding(edges, px, py) != 0 {
            cov += 1
          }
        }
      }
      alpha.push(((cov * 255 + 8) / 16).to_byte())
    }
  }
  let adv = match self.advance(cp) {
    Some(a) => (Float::from_int(a) * scale + (0.5 : Float)).to_int()
    None => (size_px * 0.55).to_int()
  }
  let arr : FixedArray[Byte] = FixedArray::make(alpha.length(), b'\x00')
  for i = 0; i < alpha.length(); i = i + 1 {
    arr[i] = alpha[i]
  }
  Some({
    width: w,
    height: h,
    bearing_x: bx0,
    bearing_y: by1,
    advance: adv,
    alpha: Bytes::from_array(arr),
  })
}
