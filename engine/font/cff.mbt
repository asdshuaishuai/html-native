// engine/font/cff.mbt — CFF/OTF（非 CID）Type2 charstring 解析 + 曲线展平。
// 仅用于 glyf 缺失的 CFF 字体；glyf 优先。支持 common Type2 操作与 local/global subr。

struct CffInfo {
  cs_off : Int
  gsubrs_off : Int
  lsubrs_off : Int
  fdselect_off : Int
  fd_lsubrs : Array[Int]
  has : Bool
}

fn cff_index_count(b : Bytes, off : Int) -> Int {
  if off < 0 || off + 2 > b.length() { return 0 }
  u16(b, off)
}

fn cff_index_off_size(b : Bytes, off : Int) -> Int {
  let n = cff_index_count(b, off)
  if n == 0 { return 0 }
  if off + 3 > b.length() { return 0 }
  u8(b, off + 2)
}

fn cff_read_off(b : Bytes, pos : Int, osz : Int) -> Int {
  let mut v = 0
  let mut i = 0
  while i < osz {
    v = (v << 8) | u8(b, pos + i)
    i += 1
  }
  v
}

fn cff_index_data_start(b : Bytes, off : Int) -> Int {
  let n = cff_index_count(b, off)
  if n == 0 { return off + 2 }
  off + 3 + (n + 1) * cff_index_off_size(b, off)
}

fn cff_index_end(b : Bytes, off : Int) -> Int {
  let n = cff_index_count(b, off)
  if n == 0 { return off + 2 }
  let osz = cff_index_off_size(b, off)
  if osz <= 0 { return off + 2 }
  let last = cff_read_off(b, off + 3 + n * osz, osz)
  cff_index_data_start(b, off) + last - 1
}

fn cff_index_item(b : Bytes, off : Int, i : Int) -> (Int, Int) {
  let n = cff_index_count(b, off)
  if i < 0 || i >= n { return (0, 0) }
  let osz = cff_index_off_size(b, off)
  if osz <= 0 { return (0, 0) }
  let o1 = cff_read_off(b, off + 3 + i * osz, osz)
  let o2 = cff_read_off(b, off + 3 + (i + 1) * osz, osz)
  let start = cff_index_data_start(b, off) + o1 - 1
  (start, o2 - o1)
}

struct CffDict {
  mut charstrings : Int
  mut private_size : Int
  mut private_off : Int
  mut subrs : Int
  mut fdarray : Int
  mut fdselect : Int
  mut is_cid : Bool
}

fn cff_parse_dict(b : Bytes, start : Int, end : Int) -> CffDict {
  let d : CffDict = { charstrings: 0, private_size: 0, private_off: 0, subrs: 0, fdarray: 0, fdselect: 0, is_cid: false }
  let mut st : Array[Int] = []
  let mut i = start
  while i < end && i < b.length() {
    let b0 = u8(b, i)
    if b0 == 30 {
      i += 1
      while i < end {
        let v = u8(b, i)
        i += 1
        if (v >> 4) == 15 || (v & 15) == 15 { break }
      }
      st.push(0)
    } else if b0 == 28 {
      if i + 2 < end { st.push(i16(b, i + 1)); i += 3 } else { break }
    } else if b0 == 29 {
      if i + 4 < end { st.push(u32(b, i + 1)); i += 5 } else { break }
    } else if b0 >= 32 && b0 <= 246 {
      st.push(b0 - 139); i += 1
    } else if b0 >= 247 && b0 <= 250 {
      if i + 1 < end { st.push((b0 - 247) * 256 + u8(b, i + 1) + 108); i += 2 } else { break }
    } else if b0 >= 251 && b0 <= 254 {
      if i + 1 < end { st.push(-(b0 - 251) * 256 - u8(b, i + 1) - 108); i += 2 } else { break }
    } else if b0 == 12 {
      if i + 1 >= end { break }
      let op = u8(b, i + 1)
      i += 2
      if op == 30 {
        d.is_cid = true
      } else if op == 36 && st.length() > 0 {
        d.fdarray = st[st.length() - 1]
      } else if op == 37 && st.length() > 0 {
        d.fdselect = st[st.length() - 1]
      }
      st = []
    } else {
      i += 1
      let n = st.length()
      if b0 == 17 && n > 0 {
        d.charstrings = st[n - 1]
      } else if b0 == 18 && n >= 2 {
        d.private_size = st[n - 2]
        d.private_off = st[n - 1]
      } else if b0 == 19 && n > 0 {
        d.subrs = st[n - 1]
      }
      st = []
    }
  }
  d
}

fn parse_cff_info(b : Bytes, cff_off : Int) -> CffInfo {
  let empty0 : Array[Int] = []
  if cff_off < 0 || cff_off + 4 > b.length() {
    return { cs_off: -1, gsubrs_off: -1, lsubrs_off: -1, fdselect_off: -1, fd_lsubrs: empty0, has: false }
  }
  let hdr = cff_off + u8(b, cff_off + 2)
  let name_off = hdr
  let top_off = cff_index_end(b, name_off)
  let (ts, tl) = cff_index_item(b, top_off, 0)
  let empty : Array[Int] = []
  if tl <= 0 { return { cs_off: -1, gsubrs_off: -1, lsubrs_off: -1, fdselect_off: -1, fd_lsubrs: empty, has: false } }
  let dict = cff_parse_dict(b, ts, ts + tl)
  let string_off = cff_index_end(b, top_off)
  let gsubrs_off = cff_index_end(b, string_off)
  let cs_off = if dict.charstrings > 0 { cff_off + dict.charstrings } else { -1 }
  let mut lsubrs_off = -1
  if dict.private_size > 0 && dict.private_off > 0 {
    let pbase = cff_off + dict.private_off
    let pd = cff_parse_dict(b, pbase, pbase + dict.private_size)
    if pd.subrs > 0 { lsubrs_off = pbase + pd.subrs }
  }
  let fd_lsubrs : Array[Int] = []
  let mut fdselect_off = -1
  if dict.is_cid {
    if dict.fdarray > 0 {
      let fa = cff_off + dict.fdarray
      let nfd = cff_index_count(b, fa)
      let mut fi = 0
      while fi < nfd {
        let (fs, fl) = cff_index_item(b, fa, fi)
        let mut ls = -1
        if fl > 0 {
          let fdict = cff_parse_dict(b, fs, fs + fl)
          if fdict.private_size > 0 && fdict.private_off > 0 {
            let pbase = cff_off + fdict.private_off
            let pd = cff_parse_dict(b, pbase, pbase + fdict.private_size)
            if pd.subrs > 0 { ls = pbase + pd.subrs }
          }
        }
        fd_lsubrs.push(ls)
        fi += 1
      }
    }
    if dict.fdselect > 0 {
      fdselect_off = cff_off + dict.fdselect
    }
  }
  { cs_off, gsubrs_off, lsubrs_off, fdselect_off, fd_lsubrs, has: cs_off >= 0 }
}

struct CffState {
  mut x : Float
  mut y : Float
  contours : Array[Array[GlyphPoint]]
  mut cur : Array[GlyphPoint]
  mut stack : Array[Int]
  mut nstems : Int
  mut depth : Int
  lsubrs_off : Int
}

fn cff_move(st : CffState, nx : Float, ny : Float) -> Unit {
  if st.cur.length() > 0 {
    st.cur.push(st.cur[0])
    st.contours.push(st.cur)
    st.cur = []
  }
  st.x = nx
  st.y = ny
  st.cur.push({ x: nx, y: ny, on: true })
}

fn cff_line(st : CffState, dx : Float, dy : Float) -> Unit {
  st.x = st.x + dx
  st.y = st.y + dy
  st.cur.push({ x: st.x, y: st.y, on: true })
}

fn cff_curve(st : CffState, dx1 : Float, dy1 : Float, dx2 : Float, dy2 : Float, dx3 : Float, dy3 : Float) -> Unit {
  let x0 = st.x
  let y0 = st.y
  let x1 = x0 + dx1
  let y1 = y0 + dy1
  let x2 = x1 + dx2
  let y2 = y1 + dy2
  let x3 = x2 + dx3
  let y3 = y2 + dy3
  let mut i = 1
  while i <= 8 {
    let t = Float::from_int(i) / (8.0 : Float)
    let u = (1.0 : Float) - t
    let a = u * u * u
    let b = (3.0 : Float) * u * u * t
    let c = (3.0 : Float) * u * t * t
    let d = t * t * t
    let px = a * x0 + b * x1 + c * x2 + d * x3
    let py = a * y0 + b * y1 + c * y2 + d * y3
    st.cur.push({ x: px, y: py, on: true })
    i += 1
  }
  st.x = x3
  st.y = y3
}

fn cff_bias(n : Int) -> Int {
  if n < 1240 { 107 } else if n < 33900 { 1131 } else { 32768 }
}

fn cff_run(f : Font, st : CffState, start : Int, end : Int) -> Unit {
  if st.depth > 12 { return }
  st.depth += 1
  let b = f.bytes
  let mut i = start
  while i < end && i < b.length() {
    let b0 = u8(b, i)
    if b0 >= 32 && b0 <= 246 {
      st.stack.push(b0 - 139); i += 1
    } else if b0 >= 247 && b0 <= 250 {
      if i + 1 < end { st.stack.push((b0 - 247) * 256 + u8(b, i + 1) + 108) }
      i += 2
    } else if b0 >= 251 && b0 <= 254 {
      if i + 1 < end { st.stack.push(-(b0 - 251) * 256 - u8(b, i + 1) - 108) }
      i += 2
    } else if b0 == 28 {
      if i + 2 < end { st.stack.push(i16(b, i + 1)) }
      i += 3
    } else if b0 == 255 {
      if i + 4 < end {
        let v = u32(b, i + 1)
        st.stack.push(v / 65536)
      }
      i += 5
    } else if b0 == 12 {
      if i + 1 >= end { break }
      let op = u8(b, i + 1)
      i += 2
      cff_escape(st, op)
    } else {
      i += 1
      let n = st.stack.length()
      if b0 == 1 || b0 == 3 || b0 == 18 || b0 == 23 {
        st.nstems += n / 2
        st.stack = []
      } else if b0 == 19 || b0 == 20 {
        st.nstems += n / 2
        st.stack = []
        let skip = (st.nstems + 7) / 8
        i += skip
      } else if b0 == 21 {
        if n >= 2 {
          cff_move(st, st.x + Float::from_int(st.stack[n - 2]), st.y + Float::from_int(st.stack[n - 1]))
        }
        st.stack = []
      } else if b0 == 22 {
        if n >= 1 { cff_move(st, st.x + Float::from_int(st.stack[n - 1]), st.y) }
        st.stack = []
      } else if b0 == 4 {
        if n >= 1 { cff_move(st, st.x, st.y + Float::from_int(st.stack[n - 1])) }
        st.stack = []
      } else if b0 == 5 {
        let mut k = 0
        while k + 1 < n {
          cff_line(st, Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1]))
          k += 2
        }
        st.stack = []
      } else if b0 == 6 || b0 == 7 {
        let mut k = 0
        let mut horizontal = b0 == 6
        while k < n {
          if horizontal {
            cff_line(st, Float::from_int(st.stack[k]), 0.0)
          } else {
            cff_line(st, 0.0, Float::from_int(st.stack[k]))
          }
          horizontal = !horizontal
          k += 1
        }
        st.stack = []
      } else if b0 == 8 {
        let mut k = 0
        while k + 5 < n {
          cff_curve(st, Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1]), Float::from_int(st.stack[k + 2]), Float::from_int(st.stack[k + 3]), Float::from_int(st.stack[k + 4]), Float::from_int(st.stack[k + 5]))
          k += 6
        }
        st.stack = []
      } else if b0 == 24 {
        let mut k = 0
        while k + 7 < n {
          cff_curve(st, Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1]), Float::from_int(st.stack[k + 2]), Float::from_int(st.stack[k + 3]), Float::from_int(st.stack[k + 4]), Float::from_int(st.stack[k + 5]))
          k += 6
        }
        if k + 1 < n { cff_line(st, Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1])) }
        st.stack = []
      } else if b0 == 25 {
        let mut k = 0
        while k + 7 < n {
          cff_line(st, Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1]))
          k += 2
        }
        if k + 5 < n {
          cff_curve(st, Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1]), Float::from_int(st.stack[k + 2]), Float::from_int(st.stack[k + 3]), Float::from_int(st.stack[k + 4]), Float::from_int(st.stack[k + 5]))
        }
        st.stack = []
      } else if b0 == 26 {
        let mut k = 0
        let mut dx1 = 0
        if n % 4 == 1 { dx1 = st.stack[0]; k = 1 }
        while k + 3 < n {
          cff_curve(st, Float::from_int(dx1), Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1]), Float::from_int(st.stack[k + 2]), 0.0, Float::from_int(st.stack[k + 3]))
          dx1 = 0
          k += 4
        }
        st.stack = []
      } else if b0 == 27 {
        let mut k = 0
        let mut dy1 = 0
        if n % 4 == 1 { dy1 = st.stack[0]; k = 1 }
        while k + 3 < n {
          cff_curve(st, Float::from_int(st.stack[k]), Float::from_int(dy1), Float::from_int(st.stack[k + 1]), Float::from_int(st.stack[k + 2]), Float::from_int(st.stack[k + 3]), 0.0)
          dy1 = 0
          k += 4
        }
        st.stack = []
      } else if b0 == 30 || b0 == 31 {
        let mut k = 0
        let mut horiz = b0 == 31
        while k + 3 < n {
          let last = k + 4 == n
          if horiz {
            cff_curve(st, Float::from_int(st.stack[k]), 0.0, Float::from_int(st.stack[k + 1]), Float::from_int(st.stack[k + 2]), 0.0, Float::from_int(st.stack[k + 3]))
          } else {
            cff_curve(st, 0.0, Float::from_int(st.stack[k]), Float::from_int(st.stack[k + 1]), Float::from_int(st.stack[k + 2]), Float::from_int(st.stack[k + 3]), 0.0)
          }
          if last { break }
          horiz = !horiz
          k += 4
        }
        st.stack = []
      } else if b0 == 10 || b0 == 29 {
        if n > 0 {
          let idx = st.stack[n - 1]
          let ns : Array[Int] = []
          let mut jj = 0
          while jj < n - 1 { ns.push(st.stack[jj]); jj += 1 }
          st.stack = ns
          let off = if b0 == 10 { st.lsubrs_off } else { f.cff_gsubrs_off }
          if off >= 0 {
            let cnt = cff_index_count(b, off)
            let si = idx + cff_bias(cnt)
            if si >= 0 && si < cnt {
              let (s, l) = cff_index_item(b, off, si)
              if l > 0 { cff_run(f, st, s, s + l) }
            }
          }
        }
      } else if b0 == 11 {
        st.depth -= 1
        return
      } else if b0 == 14 {
        st.stack = []
      } else {
        st.stack = []
      }
    }
  }
  st.depth -= 1
}

fn cff_escape(st : CffState, op : Int) -> Unit {
  let n = st.stack.length()
  if op == 34 && n >= 7 {
    // hflex: dx1 dx2 dy2 dx3 dx4 dx5 dy5 dx6
    cff_curve(st, Float::from_int(st.stack[0]), 0.0, Float::from_int(st.stack[1]), Float::from_int(st.stack[2]), Float::from_int(st.stack[3]), 0.0)
    cff_curve(st, Float::from_int(st.stack[4]), 0.0, Float::from_int(st.stack[5]), Float::from_int(st.stack[6]), 0.0, 0.0)
  } else if op == 35 && n >= 13 {
    cff_curve(st, Float::from_int(st.stack[0]), Float::from_int(st.stack[1]), Float::from_int(st.stack[2]), Float::from_int(st.stack[3]), Float::from_int(st.stack[4]), Float::from_int(st.stack[5]))
    cff_curve(st, Float::from_int(st.stack[6]), Float::from_int(st.stack[7]), Float::from_int(st.stack[8]), Float::from_int(st.stack[9]), Float::from_int(st.stack[10]), Float::from_int(st.stack[11]))
  } else if op == 36 && n >= 9 {
    cff_curve(st, Float::from_int(st.stack[0]), 0.0, Float::from_int(st.stack[1]), Float::from_int(st.stack[2]), Float::from_int(st.stack[3]), 0.0)
    cff_curve(st, Float::from_int(st.stack[4]), 0.0, Float::from_int(st.stack[5]), Float::from_int(st.stack[6]), 0.0, Float::from_int(st.stack[7]))
  } else if op == 37 && n >= 11 {
    cff_curve(st, Float::from_int(st.stack[0]), Float::from_int(st.stack[1]), Float::from_int(st.stack[2]), Float::from_int(st.stack[3]), Float::from_int(st.stack[4]), Float::from_int(st.stack[5]))
    cff_curve(st, Float::from_int(st.stack[6]), Float::from_int(st.stack[7]), Float::from_int(st.stack[8]), Float::from_int(st.stack[9]), 0.0, Float::from_int(st.stack[10]))
  }
  st.stack = []
}

fn cff_fd_for_gid(f : Font, gid : Int) -> Int {
  let b = f.bytes
  let off = f.cff_fdselect_off
  if off < 0 || off + 1 >= b.length() { return -1 }
  let fmt = u8(b, off)
  if fmt == 0 {
    if off + 1 + gid < b.length() { return u8(b, off + 1 + gid) }
    return -1
  }
  if fmt == 3 {
    if off + 3 > b.length() { return -1 }
    let nr = u16(b, off + 1)
    let mut i = 0
    while i < nr && off + 3 + i * 3 + 4 <= b.length() {
      let first = u16(b, off + 3 + i * 3)
      let fd = u8(b, off + 3 + i * 3 + 2)
      let next = if i + 1 < nr { u16(b, off + 3 + (i + 1) * 3) } else { u16(b, off + 3 + nr * 3) }
      if gid >= first && gid < next { return fd }
      i += 1
    }
  }
  -1
}

fn cff_glyph_points(f : Font, gid : Int) -> Array[Array[GlyphPoint]]? {
  if !f.cff_has || f.cff_cs_off < 0 {
    return None
  }
  let (s, l) = cff_index_item(f.bytes, f.cff_cs_off, gid)
  if l <= 0 {
    return None
  }
  let mut lsubrs = f.cff_lsubrs_off
  if f.cff_fdselect_off >= 0 && f.cff_fd_lsubrs.length() > 0 {
    let fd = cff_fd_for_gid(f, gid)
    if fd >= 0 && fd < f.cff_fd_lsubrs.length() {
      lsubrs = f.cff_fd_lsubrs[fd]
    }
  }
  let st : CffState = { x: 0.0, y: 0.0, contours: [], cur: [], stack: [], nstems: 0, depth: 0, lsubrs_off: lsubrs }
  cff_run(f, st, s, s + l)
  if st.cur.length() > 0 {
    st.cur.push(st.cur[0])
    st.contours.push(st.cur)
  }
  Some(st.contours)
}
