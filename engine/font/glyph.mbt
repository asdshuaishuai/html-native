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

fn f2dot14(b : Bytes, o : Int) -> Float {
  Float::from_int(i16s(b, o)) / (16384.0 : Float)
}

fn point_at(contours : Array[Array[GlyphPoint]], idx : Int) -> (Float, Float)? {
  if idx < 0 { return None }
  let mut k = 0
  for c in contours {
    for pt in c {
      if k == idx { return Some((pt.x, pt.y)) }
      k += 1
    }
  }
  None
}

fn Font::glyph_points_gid(self : Font, gid : Int, depth : Int) -> Array[Array[GlyphPoint]]? {
  if depth > 8 || gid <= 0 || gid >= self.num_glyphs {
    return None
  }
  if self.cff_has && self.glyf_off < 0 {
    return cff_glyph_points(self, gid)
  }
  let b = self.bytes
  let off = glyph_offset(self, gid)
  if off < 0 {
    return None
  }
  let ncont = i16s(b, off)
  if ncont < 0 {
    // 复合字形：逐组件解析 + 变换（仅支持 ARGS_ARE_XY_VALUES；不支持点对齐）
    let mut p = off + 10
    let out : Array[Array[GlyphPoint]] = []
    let mut more = true
    while more {
      if p + 4 > b.length() {
        return None
      }
      let flags = u16s(b, p)
      let cgid = u16s(b, p + 2)
      p += 4
      let mut dx : Float = 0.0
      let mut dy : Float = 0.0
      let mut arg1 = 0
      let mut arg2 = 0
      if (flags & 1) != 0 {
        if p + 4 > b.length() { return None }
        arg1 = i16s(b, p)
        arg2 = i16s(b, p + 2)
        p += 4
      } else {
        if p + 2 > b.length() { return None }
        let ax = u8s(b, p)
        let ay = u8s(b, p + 1)
        arg1 = if ax >= 128 { ax - 256 } else { ax }
        arg2 = if ay >= 128 { ay - 256 } else { ay }
        p += 2
      }
      let point_mode = (flags & 2) == 0
      if !point_mode {
        dx = Float::from_int(arg1)
        dy = Float::from_int(arg2)
      }
      let mut a : Float = 1.0
      let mut bb : Float = 0.0
      let mut cc : Float = 0.0
      let mut d : Float = 1.0
      if (flags & 8) != 0 {
        if p + 2 > b.length() { return None }
        let sc = f2dot14(b, p)
        p += 2
        a = sc
        d = sc
      } else if (flags & 64) != 0 {
        if p + 4 > b.length() { return None }
        a = f2dot14(b, p)
        d = f2dot14(b, p + 2)
        p += 4
      } else if (flags & 128) != 0 {
        if p + 8 > b.length() { return None }
        a = f2dot14(b, p)
        bb = f2dot14(b, p + 2)
        cc = f2dot14(b, p + 4)
        d = f2dot14(b, p + 6)
        p += 8
      }
      match self.glyph_points_gid(cgid, depth + 1) {
        Some(comp) => {
          let tcomp : Array[Array[GlyphPoint]] = []
          for contour in comp {
            let nc : Array[GlyphPoint] = []
            for pt in contour {
              nc.push({
                x: a * pt.x + cc * pt.y + dx,
                y: bb * pt.x + d * pt.y + dy,
                on: pt.on,
              })
            }
            tcomp.push(nc)
          }
          if point_mode {
            // 点对齐：父复合点 arg1 对齐到组件（变换后）点 arg2。
            match (point_at(out, arg1), point_at(tcomp, arg2)) {
              (Some((px, py)), Some((cx2, cy2))) => {
                let ox = px - cx2
                let oy = py - cy2
                for contour in tcomp {
                  let mut ci = 0
                  while ci < contour.length() {
                    let pt = contour[ci]
                    contour[ci] = { x: pt.x + ox, y: pt.y + oy, on: pt.on }
                    ci += 1
                  }
                }
              }
              _ => return None
            }
          }
          for contour in tcomp {
            out.push(contour)
          }
        }
        None => ()
      }
      more = (flags & 32) != 0
    }
    if out.length() == 0 {
      return None
    }
    Some(out)
  } else if ncont == 0 {
    return None
  } else {
    if ncont > 64 {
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
}

/// 解析 glyph 的轮廓点（字体单位）；支持简单与复合字形；CFF/空字形返回 None。
pub fn Font::glyph_points(self : Font, cp : Int) -> Array[Array[GlyphPoint]]? {
  let gid = self.glyph_id(cp)
  self.glyph_points_gid(gid, 0)
}

fn quad_push(out : Array[(Float, Float)], p0 : (Float, Float), c : (Float, Float), p1 : (Float, Float)) -> Unit {
  let segs = 8
  let mut i = 1
  while i <= segs {
    let t = Float::from_int(i) / Float::from_int(segs)
    let mt = (1.0 : Float) - t
    let x = mt * mt * p0.0 + (2.0 : Float) * mt * t * c.0 + t * t * p1.0
    let y = mt * mt * p0.1 + (2.0 : Float) * mt * t * c.1 + t * t * p1.1
    out.push((x, y))
    i += 1
  }
}

fn flatten_contour(c : Array[GlyphPoint]) -> Array[(Float, Float)] {
  // TrueType 二次贝塞尔：on 点直线；on→off→on 二次曲线；off→off 取中点；8 段线性化。
  let n = c.length()
  let out : Array[(Float, Float)] = []
  if n == 0 {
    return out
  }
  let mut cur : (Float, Float) = (0.0, 0.0)
  let mut start_idx = 0
  if c[0].on {
    cur = (c[0].x, c[0].y)
    start_idx = 1
  } else if c[n - 1].on {
    cur = (c[n - 1].x, c[n - 1].y)
    start_idx = 0
  } else {
    cur = ((c[0].x + c[n - 1].x) * (0.5 : Float), (c[0].y + c[n - 1].y) * (0.5 : Float))
    start_idx = 0
  }
  out.push(cur)
  let mut done = 0
  let mut i = 0
  while done < n {
    let p = c[(start_idx + i) % n]
    if p.on {
      out.push((p.x, p.y))
      cur = (p.x, p.y)
      i += 1
      done += 1
    } else {
      let nxt = c[(start_idx + i + 1) % n]
      if nxt.on {
        quad_push(out, cur, (p.x, p.y), (nxt.x, nxt.y))
        cur = (nxt.x, nxt.y)
        i += 2
        done += 2
      } else {
        let mid = ((p.x + nxt.x) * (0.5 : Float), (p.y + nxt.y) * (0.5 : Float))
        quad_push(out, cur, (p.x, p.y), mid)
        cur = mid
        i += 1
        done += 1
      }
    }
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
  let gid = self.glyph_id(cp)
  if gid <= 0 { return None }
  self.raster_glyph_gid(gid, size_px)
}

pub fn Font::raster_glyph_gid(self : Font, gid : Int, size_px : Double) -> RasterGlyph? {
  let contours = match self.glyph_points_gid(gid, 0) {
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
  // 扫描线光栅：每像素行 4 个子行，按边交点排序后用非零环绕填充 span，
  // 水平方向按覆盖长度精确积分（替代 4×4 逐点 winding，CJK 复杂字形快数倍）。
  let cov : Array[Int] = Array::make(w * h, 0)
  for yy = 0; yy < h; yy = yy + 1 {
    for sy = 0; sy < 2; sy = sy + 1 {
      let py = (Float::from_int(by1 - yy) - (Float::from_int(sy) + (0.5 : Float)) / (2.0 : Float)) / scale
      let xs : Array[(Float, Int)] = []
      for e in edges {
        let (ax, ay, bx, by) = e
        let mut dir = 0
        if ay <= py && py < by {
          dir = 1
        } else if by <= py && py < ay {
          dir = -1
        }
        if dir != 0 {
          let t = (py - ay) / (by - ay)
          let x = ax + (bx - ax) * t
          xs.push((x * scale - Float::from_int(bx0), dir))
        }
      }
      if xs.length() < 2 {
        continue
      }
      // 插入排序（每子行交点数很小）
      let mut i = 1
      while i < xs.length() {
        let v = xs[i]
        let mut j = i - 1
        while j >= 0 && xs[j].0 > v.0 {
          xs[j + 1] = xs[j]
          j -= 1
        }
        xs[j + 1] = v
        i += 1
      }
      let mut wind = 0
      let mut k = 0
      while k + 1 < xs.length() {
        wind += xs[k].1
        let x0 = xs[k].0
        let x1 = xs[k + 1].0
        if wind != 0 && x1 > x0 {
          // 定点 q8：x*256；重叠长度 q8 再除以 2 子行，得到像素覆盖率（0..256）。
          let x0q = (x0 * (256.0 : Float)).floor().to_int().max(0)
          let x1q = (x1 * (256.0 : Float)).ceil().to_int().min(w * 256)
          let mut px = x0q >> 8
          let end = (x1q + 255) >> 8
          while px < end && px < w {
            let lq = x0q.max(px << 8)
            let rq = x1q.min((px + 1) << 8)
            if rq > lq {
              cov[yy * w + px] += (rq - lq) >> 1
            }
            px += 1
          }
        }
        k += 1
      }
    }
  }
  let alpha : Array[Byte] = []
  for i = 0; i < w * h; i = i + 1 {
    let a = (cov[i] * 255 + 128) / 256
    alpha.push(a.max(0).min(255).to_byte())
  }
  let adv = match self.advance_gid(gid) {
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
