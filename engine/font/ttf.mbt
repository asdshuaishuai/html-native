// engine/font — 纯 wasm 文本栈第一步：TrueType/OpenType (sfnt) 字体度量解析。
// 仅解析 head/hhea/maxp/hmtx/cmap（format 4/12/0），提供 unitsPerEm、ascent/descent/lineGap、
// codepoint→glyph id、advance、按 px 的 measure。尚未解析 glyf/CFF 轮廓与光栅/整形（M4 后续）。
// 支持 .ttf 与 .ttc（取第一个 face）。

pub(all) struct Font {
  bytes : Bytes
  units_per_em : Int
  ascender : Int
  descender : Int
  line_gap : Int
  num_glyphs : Int
  num_hmetrics : Int
  hmtx_off : Int
  cmap_off : Int
  cmap_format : Int
  glyf_off : Int
  loca_off : Int
  loca_long : Bool
  kern_pairs : Map[Int, Int]
  gpos_c1 : Map[Int, Int]
  gpos_c2 : Map[Int, Int]
  gpos_mat : Map[Int, Int]
  gpos_on : Bool
  cff_cs_off : Int
  cff_gsubrs_off : Int
  cff_lsubrs_off : Int
  cff_fdselect_off : Int
  cff_fd_lsubrs : Array[Int]
  cff_has : Bool
  gsub_lig : Map[Int, Array[Ligature]]
}

fn u8(b : Bytes, o : Int) -> Int {
  if o < 0 || o >= b.length() {
    return 0
  }
  b[o].to_int() & 0xFF
}

fn u16(b : Bytes, o : Int) -> Int {
  (u8(b, o) << 8) | u8(b, o + 1)
}

fn i16(b : Bytes, o : Int) -> Int {
  let v = u16(b, o)
  if v >= 32768 { v - 65536 } else { v }
}

fn u32(b : Bytes, o : Int) -> Int {
  (u8(b, o) << 24) | (u8(b, o + 1) << 16) | (u8(b, o + 2) << 8) | u8(b, o + 3)
}

fn tag_at(b : Bytes, o : Int) -> Int {
  (u8(b, o) << 24) | (u8(b, o + 1) << 16) | (u8(b, o + 2) << 8) | u8(b, o + 3)
}

fn find_table(b : Bytes, base : Int, tag : Int) -> Int {
  let n = u16(b, base + 4)
  let mut i = 0
  while i < n {
    let rec = base + 12 + i * 16
    if tag_at(b, rec) == tag {
      return u32(b, rec + 8)
    }
    i += 1
  }
  -1
}

fn tag(a : Int, b : Int, c : Int, d : Int) -> Int {
  (a << 24) | (b << 16) | (c << 8) | d
}

fn parse_kern(b : Bytes, off : Int) -> Map[Int, Int] {
  let pairs : Map[Int, Int] = Map([])
  if off < 0 || off + 4 > b.length() {
    return pairs
  }
  let ntables = u16(b, off + 2)
  let mut p = off + 4
  let mut t = 0
  while t < ntables && p + 6 <= b.length() {
    let length = u16(b, p + 2)
    let coverage = u16(b, p + 4)
    let fmt = (coverage >> 8) & 0xFF
    if fmt == 0 && p + 14 <= b.length() {
      let npairs = u16(b, p + 6)
      let mut q = p + 14
      let mut i = 0
      while i < npairs && q + 6 <= b.length() {
        let l = u16(b, q)
        let r = u16(b, q + 2)
        let v = i16(b, q + 4)
        pairs.set((l << 16) | r, v)
        q += 6
        i += 1
      }
    }
    if length < 6 {
      break
    }
    p += length
    t += 1
  }
  pairs
}


struct GposData {
  pairs : Map[Int, Int]
  c1 : Map[Int, Int]
  c2 : Map[Int, Int]
  mat : Map[Int, Int]
  on : Bool
}

fn parse_coverage(b : Bytes, off : Int) -> Array[Int] {
  let out : Array[Int] = []
  if off < 0 || off + 4 > b.length() {
    return out
  }
  let fmt = u16(b, off)
  if fmt == 1 {
    let n = u16(b, off + 2)
    let mut i = 0
    while i < n && off + 4 + i * 2 + 2 <= b.length() {
      out.push(u16(b, off + 4 + i * 2))
      i += 1
    }
  } else if fmt == 2 {
    let n = u16(b, off + 2)
    let mut i = 0
    while i < n && off + 4 + i * 6 + 6 <= b.length() {
      let start = u16(b, off + 4 + i * 6)
      let end = u16(b, off + 4 + i * 6 + 2)
      let idx = u16(b, off + 4 + i * 6 + 4)
      let mut g = start
      while g <= end && g - start + idx == out.length() {
        out.push(g)
        g += 1
      }
      i += 1
    }
  }
  out
}

fn parse_classdef(b : Bytes, off : Int) -> Map[Int, Int] {
  let m : Map[Int, Int] = Map([])
  if off < 0 || off + 4 > b.length() {
    return m
  }
  let fmt = u16(b, off)
  if fmt == 1 {
    let start = u16(b, off + 2)
    let n = u16(b, off + 4)
    let mut i = 0
    while i < n && off + 6 + i * 2 + 2 <= b.length() {
      m.set(start + i, u16(b, off + 6 + i * 2))
      i += 1
    }
  } else if fmt == 2 {
    let n = u16(b, off + 2)
    let mut i = 0
    while i < n && off + 4 + i * 6 + 6 <= b.length() {
      let start = u16(b, off + 4 + i * 6)
      let end = u16(b, off + 4 + i * 6 + 2)
      let cl = u16(b, off + 4 + i * 6 + 4)
      let mut g = start
      while g <= end {
        m.set(g, cl)
        g += 1
      }
      i += 1
    }
  }
  m
}

fn gpos_value_size(fmt : Int) -> Int {
  let mut n = 0
  let mut i = 0
  while i < 8 {
    if (fmt & (1 << i)) != 0 { n += 1 }
    i += 1
  }
  n * 2
}

fn gpos_xadvance(b : Bytes, pos : Int, fmt : Int) -> Int {
  if (fmt & 4) == 0 {
    return 0
  }
  let mut off = 0
  if (fmt & 1) != 0 { off += 2 }
  if (fmt & 2) != 0 { off += 2 }
  i16(b, pos + off)
}

fn parse_gpos(b : Bytes, gpos_off : Int) -> GposData {
  let pairs : Map[Int, Int] = Map([])
  let c1 : Map[Int, Int] = Map([])
  let c2 : Map[Int, Int] = Map([])
  let mat : Map[Int, Int] = Map([])
  let mut on = false
  if gpos_off < 0 || gpos_off + 10 > b.length() {
    return { pairs, c1, c2, mat, on }
  }
  let feat_list = gpos_off + u16(b, gpos_off + 6)
  let lookup_list = gpos_off + u16(b, gpos_off + 8)
  if feat_list + 2 > b.length() || lookup_list + 2 > b.length() {
    return { pairs, c1, c2, mat, on }
  }
  let fcount = u16(b, feat_list)
  let kern_tag = tag('k', 'e', 'r', 'n')
  let lookup_indices : Array[Int] = []
  let mut fi = 0
  while fi < fcount && feat_list + 2 + fi * 6 + 6 <= b.length() {
    let rec = feat_list + 2 + fi * 6
    if tag_at(b, rec) == kern_tag {
      let foff = feat_list + u16(b, rec + 4)
      if foff + 4 <= b.length() {
        let lcount = u16(b, foff + 2)
        let mut li = 0
        while li < lcount && foff + 4 + li * 2 + 2 <= b.length() {
          lookup_indices.push(u16(b, foff + 4 + li * 2))
          li += 1
        }
      }
    }
    fi += 1
  }
  let lcount = u16(b, lookup_list)
  for idx in lookup_indices {
    if idx >= lcount {
      continue
    }
    let loff = lookup_list + u16(b, lookup_list + 2 + idx * 2)
    if loff + 6 > b.length() {
      continue
    }
    let ltype = u16(b, loff)
    if ltype != 2 {
      continue
    }
    let scount = u16(b, loff + 4)
    let mut si = 0
    while si < scount && loff + 6 + si * 2 + 2 <= b.length() {
      let soff = loff + u16(b, loff + 6 + si * 2)
      if soff + 8 > b.length() {
        si += 1
        continue
      }
      let fmt = u16(b, soff)
      let cov_off = soff + u16(b, soff + 2)
      let vf1 = u16(b, soff + 4)
      let vf2 = u16(b, soff + 6)
      let sz1 = gpos_value_size(vf1)
      let sz2 = gpos_value_size(vf2)
      if fmt == 1 && soff + 10 <= b.length() {
        let psc = u16(b, soff + 8)
        let cov = parse_coverage(b, cov_off)
        let mut pi = 0
        while pi < psc && pi < cov.length() && soff + 10 + pi * 2 + 2 <= b.length() {
          let poff = soff + u16(b, soff + 10 + pi * 2)
          if poff + 2 <= b.length() {
            let np = u16(b, poff)
            let mut pos = poff + 2
            let mut j = 0
            while j < np && pos + 2 + sz1 + sz2 <= b.length() {
              let g2 = u16(b, pos)
              let v1 = gpos_xadvance(b, pos + 2, vf1)
              if v1 != 0 {
                let key = (cov[pi] << 16) | g2
                match pairs.get(key) {
                  Some(_) => ()
                  None => pairs.set(key, v1)
                }
              }
              pos += 2 + sz1 + sz2
              j += 1
            }
          }
          pi += 1
        }
        on = true
      } else if fmt == 2 && soff + 16 <= b.length() {
        let cd1 = soff + u16(b, soff + 8)
        let cd2 = soff + u16(b, soff + 10)
        let c1n = u16(b, soff + 12)
        let c2n = u16(b, soff + 14)
        let cov = parse_coverage(b, cov_off)
        let m1 = parse_classdef(b, cd1)
        let m2 = parse_classdef(b, cd2)
        for g in cov {
          match m1.get(g) {
            Some(cl) => c1.set(g, cl)
            None => c1.set(g, 0)
          }
        }
        for (g, cl) in m2 {
          c2.set(g, cl)
        }
        let mut pos = soff + 16
        let mut i = 0
        while i < c1n {
          let mut j = 0
          while j < c2n && pos + sz1 + sz2 <= b.length() {
            let v1 = gpos_xadvance(b, pos, vf1)
            if v1 != 0 {
              mat.set((i << 16) | j, v1)
            }
            pos += sz1 + sz2
            j += 1
          }
          i += 1
        }
        on = true
      }
      si += 1
    }
  }
  { pairs, c1, c2, mat, on }
}

fn pick_cmap(b : Bytes, off : Int) -> (Int, Int) {
  // 返回 (subtable offset, format)；优先 format 12，其次 format 4，再次 format 0。
  let n = u16(b, off + 2)
  let mut best_off = -1
  let mut best_fmt = -1
  let mut best_rank = 0
  let mut i = 0
  while i < n {
    let rec = off + 4 + i * 8
    let plat = u16(b, rec)
    let enc = u16(b, rec + 2)
    let sub = off + u32(b, rec + 4)
    let fmt = u16(b, sub)
    let mut rank = 0
    if fmt == 12 && ((plat == 3 && enc == 10) || plat == 0) {
      rank = 3
    } else if fmt == 4 && ((plat == 3 && enc == 1) || plat == 0) {
      rank = 2
    } else if fmt == 0 && plat == 1 {
      rank = 1
    }
    if rank > best_rank {
      best_rank = rank
      best_off = sub
      best_fmt = fmt
    }
    i += 1
  }
  (best_off, best_fmt)
}

pub fn Font::parse(bytes : Bytes) -> Font? {
  let n = bytes.length()
  if n < 12 {
    return None
  }
  let mut base = 0
  if tag_at(bytes, 0) == tag('t', 't', 'c', 'f') {
    // TTC：取第一个 face 的 offset
    if n < 16 {
      return None
    }
    base = u32(bytes, 12)
    if base + 12 > n {
      return None
    }
  }
  let ver = tag_at(bytes, base)
  let ok_ver = ver == 0x00010000 || ver == tag('t', 'r', 'u', 'e') || ver == tag('O', 'T', 'T', 'O')
  if !ok_ver {
    return None
  }
  let head = find_table(bytes, base, tag('h', 'e', 'a', 'd'))
  let hhea = find_table(bytes, base, tag('h', 'h', 'e', 'a'))
  let maxp = find_table(bytes, base, tag('m', 'a', 'x', 'p'))
  let hmtx = find_table(bytes, base, tag('h', 'm', 't', 'x'))
  let cmap = find_table(bytes, base, tag('c', 'm', 'a', 'p'))
  let glyf = find_table(bytes, base, tag('g', 'l', 'y', 'f'))
  let loca = find_table(bytes, base, tag('l', 'o', 'c', 'a'))
  let kern = find_table(bytes, base, tag('k', 'e', 'r', 'n'))
  let gpos = parse_gpos(bytes, find_table(bytes, base, tag('G', 'P', 'O', 'S')))
  let cff_off = find_table(bytes, base, tag('C', 'F', 'F', ' '))
  let cff = parse_cff_info(bytes, cff_off)
  let gsub_lig = gsub_ligature_table(bytes, find_table(bytes, base, tag('G', 'S', 'U', 'B')))
  let kern_pairs = parse_kern(bytes, kern)
  for (k, v) in gpos.pairs {
    match kern_pairs.get(k) {
      Some(_) => ()
      None => kern_pairs.set(k, v)
    }
  }
  if head < 0 || hhea < 0 || maxp < 0 || hmtx < 0 || cmap < 0 {
    return None
  }
  if head + 54 > n || hhea + 36 > n || maxp + 6 > n || cmap + 4 > n {
    return None
  }
  let units_per_em = u16(bytes, head + 18)
  if units_per_em <= 0 {
    return None
  }
  let asc = i16(bytes, hhea + 4)
  let desc = i16(bytes, hhea + 6)
  let gap = i16(bytes, hhea + 8)
  let num_hmetrics = u16(bytes, hhea + 34)
  let num_glyphs = u16(bytes, maxp + 4)
  let loca_long = u16(bytes, head + 50) != 0
  if num_hmetrics <= 0 || num_glyphs <= 0 {
    return None
  }
  let (cmap_off, cmap_fmt) = pick_cmap(bytes, cmap)
  if cmap_off < 0 || cmap_off >= n {
    return None
  }
  Some({
    bytes,
    units_per_em,
    ascender: asc,
    descender: desc,
    line_gap: gap,
    num_glyphs,
    num_hmetrics,
    hmtx_off: hmtx,
    cmap_off,
    cmap_format: cmap_fmt,
    glyf_off: glyf,
    loca_off: loca,
    loca_long,
    kern_pairs,
    gpos_c1: gpos.c1,
    gpos_c2: gpos.c2,
    gpos_mat: gpos.mat,
    gpos_on: gpos.on,
    cff_cs_off: cff.cs_off,
    cff_gsubrs_off: cff.gsubrs_off,
    cff_lsubrs_off: cff.lsubrs_off,
    cff_fdselect_off: cff.fdselect_off,
    cff_fd_lsubrs: cff.fd_lsubrs,
    cff_has: cff.has,
    gsub_lig,
  })
}

pub fn Font::units_per_em(self : Font) -> Int {
  self.units_per_em
}

pub fn Font::ascent(self : Font) -> Int {
  self.ascender
}

pub fn Font::descent(self : Font) -> Int {
  self.descender
}

pub fn Font::line_gap(self : Font) -> Int {
  self.line_gap
}

pub fn Font::glyph_id(self : Font, cp : Int) -> Int {
  let b = self.bytes
  let off = self.cmap_off
  let n = b.length()
  if self.cmap_format == 12 {
    if off + 16 > n {
      return 0
    }
    let ngroups = u32(b, off + 12)
    let mut lo = 0
    let mut hi = ngroups - 1
    while lo <= hi {
      let mid = (lo + hi) / 2
      let g = off + 16 + mid * 12
      if g + 12 > n {
        return 0
      }
      let sc = u32(b, g)
      let ec = u32(b, g + 4)
      if cp < sc {
        hi = mid - 1
      } else if cp > ec {
        lo = mid + 1
      } else {
        return u32(b, g + 8) + (cp - sc)
      }
    }
    0
  } else if self.cmap_format == 4 {
    if off + 14 > n {
      return 0
    }
    let seg_count = u16(b, off + 6) / 2
    if seg_count <= 0 {
      return 0
    }
    let end_base = off + 14
    let start_base = end_base + seg_count * 2 + 2
    let delta_base = start_base + seg_count * 2
    let range_base = delta_base + seg_count * 2
    let mut i = 0
    while i < seg_count {
      let e = u16(b, end_base + i * 2)
      if cp <= e {
        let s = u16(b, start_base + i * 2)
        if cp < s {
          return 0
        }
        let delta = u16(b, delta_base + i * 2)
        let ro = u16(b, range_base + i * 2)
        if ro == 0 {
          return (cp + delta) & 0xFFFF
        }
        let addr = range_base + i * 2 + ro + (cp - s) * 2
        if addr + 2 > n {
          return 0
        }
        let gid = u16(b, addr)
        if gid == 0 {
          return 0
        }
        return (gid + delta) & 0xFFFF
      }
      i += 1
    }
    0
  } else if self.cmap_format == 0 {
    if off + 6 + cp >= n || cp < 0 || cp > 255 {
      return 0
    }
    u8(b, off + 6 + cp)
  } else {
    0
  }
}

/// codepoint 的 advance（字体单位）；缺失返回 None。
pub fn Font::advance_gid(self : Font, gid : Int) -> Int? {
  if gid <= 0 || gid >= self.num_glyphs {
    return None
  }
  let b = self.bytes
  let idx = if gid < self.num_hmetrics { gid } else { self.num_hmetrics - 1 }
  let o = self.hmtx_off + idx * 4
  if o + 2 > b.length() {
    return None
  }
  Some(u16(b, o))
}

pub fn Font::advance(self : Font, cp : Int) -> Int? {
  self.advance_gid(self.glyph_id(cp))
}

/// 字形对 kerning（kern format 0，字体单位）；无对返回 0。
pub fn Font::kern(self : Font, g1 : Int, g2 : Int) -> Int {
  match self.kern_pairs.get((g1 << 16) | g2) {
    Some(v) => v
    None => {
      if self.gpos_on {
        match self.gpos_c1.get(g1) {
          Some(c1) => {
            let c2 = match self.gpos_c2.get(g2) {
              Some(v) => v
              None => 0
            }
            match self.gpos_mat.get((c1 << 16) | c2) {
              Some(v) => v
              None => 0
            }
          }
          None => 0
        }
      } else {
        0
      }
    }
  }
}

pub fn Font::kern_cp(self : Font, cp1 : Int, cp2 : Int) -> Int {
  self.kern(self.glyph_id(cp1), self.glyph_id(cp2))
}

pub fn Font::ascent_px(self : Font, size_px : Double) -> Double {
  self.ascender.to_double() * size_px / self.units_per_em.to_double()
}

pub fn Font::descent_px(self : Font, size_px : Double) -> Double {
  -self.descender.to_double() * size_px / self.units_per_em.to_double()
}

/// 文本宽度（px）：逐 codepoint 取 advance（字体单位）× size/unitsPerEm；缺失字形按 0.55*size 回退。
pub fn Font::measure(self : Font, text : String, size_px : Double) -> Double {
  let mut total = 0.0
  let upm = self.units_per_em.to_double()
  let mut prev_gid = 0
  for ch in text {
    let cp = ch.to_int()
    let gid = self.glyph_id(cp)
    if prev_gid > 0 && gid > 0 {
      total += self.kern(prev_gid, gid).to_double() * size_px / upm
    }
    match self.advance(cp) {
      Some(a) => total += a.to_double() * size_px / upm
      None => total += size_px * 0.55
    }
    prev_gid = gid
  }
  total
}
