// hn/engine/render — 纯 MoonBit PNG 解码（M2）。
//
// 口径与 color.mbt 一致：输出 RGBA8 非预乘、行主序、行 0 在顶部。
//
// 支持矩阵：
// - 颜色类型（均 8-bit）：6 RGBA / 2 RGB / 0 灰度 / 4 灰度+alpha / 3 调色板。
// - tRNS：调色板（alpha 表）、灰度 / RGB（透明色 → alpha=0）。
// - 过滤：0 None / 1 Sub / 2 Up / 3 Average / 4 Paeth。
// - 仅非隔行（Adam7 返回 None）；16-bit 与 1/2/4-bit 返回 None。
// - 校验：PNG 签名、每块 CRC32、zlib Adler-32（@zlib.decompress）；未知 critical 块返回 None，
//   未知 ancillary 块跳过。
// - 上限：单边 ≤ 8192；解压扫描线、输出 RGBA、IDAT 压缩数据各 ≤ 64 MiB；超限返回 None。
// - 任何非法输入返回 None，不 panic。

///|
/// 单边尺寸上限（宽/高）。
const PNG_MAX_DIM : Int32 = 8192

///|
/// 解压后原始扫描线上限（64 MiB，含每行 1 字节过滤类型）。
const PNG_MAX_RAW : Int64 = 67108864L

///|
/// IDAT 压缩数据上限（64 MiB）。
const PNG_MAX_IDAT : Int64 = 67108864L

///|
/// 内部：字节数组的一段。
priv struct PngSpan {
  start : Int32
  len : Int32
}

///|
/// 内部：PNG 签名检查（89 50 4E 47 0D 0A 1A 0A）。
fn png_has_signature(d : FixedArray[Byte]) -> Bool {
  if d.length() < 8 {
    return false
  }
  d[0].to_int() == 0x89 &&
  d[1].to_int() == 0x50 &&
  d[2].to_int() == 0x4E &&
  d[3].to_int() == 0x47 &&
  d[4].to_int() == 0x0D &&
  d[5].to_int() == 0x0A &&
  d[6].to_int() == 0x1A &&
  d[7].to_int() == 0x0A
}

///|
/// 内部：大端 u32 读取。
fn png_u32(d : FixedArray[Byte], off : Int32) -> UInt32 {
  (d[off].to_uint() << 24) |
  (d[off + 1].to_uint() << 16) |
  (d[off + 2].to_uint() << 8) |
  d[off + 3].to_uint()
}

///|
/// 内部：CRC-32（IEEE 802.3，多项式 0xEDB88320，PNG 块校验）。
fn png_crc32(d : FixedArray[Byte], start : Int32, end : Int32) -> UInt32 {
  let mut crc : UInt32 = 0xFFFFFFFFU
  let mut i = start
  while i < end {
    crc = crc ^ d[i].to_uint()
    let mut k = 0
    while k < 8 {
      if (crc & 1U) != 0U {
        crc = (crc >> 1) ^ 0xEDB88320U
      } else {
        crc = crc >> 1
      }
      k += 1
    }
    i += 1
  }
  crc ^ 0xFFFFFFFFU
}

///|
/// 内部：块类型是否匹配四字符 ASCII。
fn png_type_is(
  d : FixedArray[Byte],
  at : Int32,
  a : Int32,
  b : Int32,
  c : Int32,
  e : Int32,
) -> Bool {
  d[at].to_int() == a &&
  d[at + 1].to_int() == b &&
  d[at + 2].to_int() == c &&
  d[at + 3].to_int() == e
}

///|
/// 内部：Paeth 预测器。
fn png_paeth(a : Int32, b : Int32, c : Int32) -> Int32 {
  let p = a + b - c
  let pa = if p >= a { p - a } else { a - p }
  let pb = if p >= b { p - b } else { b - p }
  let pc = if p >= c { p - c } else { c - p }
  if pa <= pb && pa <= pc {
    a
  } else if pb <= pc {
    b
  } else {
    c
  }
}

///|
/// 内部：反过滤一行（扫描线 `rs` 处含 1 字节过滤类型；`row` 为输出当前行，`prev` 为上一行）。
fn png_unfilter_row(
  ftype : Int32,
  raw : Bytes,
  rs : Int32,
  row : FixedArray[Byte],
  prev : FixedArray[Byte],
  n : Int32,
  bpp : Int32,
) -> Bool {
  if ftype < 0 || ftype > 4 {
    return false
  }
  let mut i = 0
  while i < n {
    let x = raw[rs + 1 + i].to_int()
    let a = if i >= bpp { row[i - bpp].to_int() } else { 0 }
    let b = prev[i].to_int()
    let c = if i >= bpp { prev[i - bpp].to_int() } else { 0 }
    let v = if ftype == 0 {
      x
    } else if ftype == 1 {
      x + a
    } else if ftype == 2 {
      x + b
    } else if ftype == 3 {
      x + ((a + b) >> 1)
    } else {
      x + png_paeth(a, b, c)
    }
    row[i] = (v & 0xFF).to_byte()
    i += 1
  }
  true
}

///|
/// 内部：把一行原始采样转换为 RGBA8 写入 `out`（`out_off` 为行起点）。
fn png_store_row(
  color_type : Int32,
  row : FixedArray[Byte],
  out : FixedArray[Byte],
  out_off : Int32,
  width : Int32,
  palette : FixedArray[Byte],
  palette_entries : Int32,
  trns : FixedArray[Byte],
  trns_len : Int32,
) -> Bool {
  let mut x = 0
  while x < width {
    let o = out_off + x * 4
    if color_type == 6 {
      let s = x * 4
      out[o] = row[s]
      out[o + 1] = row[s + 1]
      out[o + 2] = row[s + 2]
      out[o + 3] = row[s + 3]
    } else if color_type == 2 {
      let s = x * 3
      let r = row[s].to_int()
      let g = row[s + 1].to_int()
      let b = row[s + 2].to_int()
      let a = if trns_len == 6 &&
        trns[0].to_int() == 0 &&
        trns[1].to_int() == r &&
        trns[2].to_int() == 0 &&
        trns[3].to_int() == g &&
        trns[4].to_int() == 0 &&
        trns[5].to_int() == b {
        b'\x00'
      } else {
        b'\xFF'
      }
      out[o] = row[s]
      out[o + 1] = row[s + 1]
      out[o + 2] = row[s + 2]
      out[o + 3] = a
    } else if color_type == 0 {
      let g = row[x]
      let a = if trns_len == 2 &&
        trns[0].to_int() == 0 &&
        trns[1].to_int() == g.to_int() {
        b'\x00'
      } else {
        b'\xFF'
      }
      out[o] = g
      out[o + 1] = g
      out[o + 2] = g
      out[o + 3] = a
    } else if color_type == 4 {
      let g = row[x * 2]
      out[o] = g
      out[o + 1] = g
      out[o + 2] = g
      out[o + 3] = row[x * 2 + 1]
    } else {
      // 调色板（color type 3）
      let idx = row[x].to_int()
      if idx >= palette_entries {
        return false
      }
      out[o] = palette[idx * 3]
      out[o + 1] = palette[idx * 3 + 1]
      out[o + 2] = palette[idx * 3 + 2]
      out[o + 3] = if idx < trns_len { trns[idx] } else { b'\xFF' }
    }
    x += 1
  }
  true
}

///|
/// 解码 PNG 字节为 RGBA8 图像（非预乘）。失败返回 None。
///
/// 与 `Image::from_ppm` 并列；支持 8-bit RGBA/RGB/灰度/灰度+alpha/调色板、非隔行、
/// 过滤 0–4、tRNS；校验签名/CRC32/Adler-32；错误与超限一律 None。
pub fn Image::from_png(bytes : Bytes) -> Image? {
  let d = bytes.to_fixedarray()
  let n = d.length()
  if n < 8 || !png_has_signature(d) {
    return None
  }
  // IHDR 状态
  let mut seen_ihdr = false
  let mut width = 0
  let mut height = 0
  let mut color_type = -1
  let mut channels = 0
  let mut raw_len : Int64 = 0L
  // PLTE / tRNS 状态
  let mut palette : FixedArray[Byte] = FixedArray::make(0, b'\x00')
  let mut palette_entries = 0
  let mut seen_plte = false
  let mut trns : FixedArray[Byte] = FixedArray::make(0, b'\x00')
  let mut trns_len = 0
  // IDAT 片段
  let idat_spans : Array[PngSpan] = []
  let mut idat_total : Int64 = 0L
  let mut seen_iend = false
  let mut pos = 8
  while pos < n {
    if n - pos < 12 {
      return None
    }
    let len64 = png_u32(d, pos).to_int64()
    let avail = (n - pos - 12).to_int64()
    if len64 > avail {
      return None
    }
    let len = len64.to_int()
    let ds = pos + 8
    let de = ds + len
    if png_crc32(d, pos + 4, de) != png_u32(d, de) {
      return None
    }
    let t0 = d[pos + 4].to_int()
    if png_type_is(d, pos + 4, 73, 72, 68, 82) {
      // IHDR
      if seen_ihdr || pos != 8 || len != 13 {
        return None
      }
      let w64 = png_u32(d, ds).to_int64()
      let h64 = png_u32(d, ds + 4).to_int64()
      if w64 <= 0L ||
        h64 <= 0L ||
        w64 > PNG_MAX_DIM.to_int64() ||
        h64 > PNG_MAX_DIM.to_int64() {
        return None
      }
      let bd = d[ds + 8].to_int()
      let ct = d[ds + 9].to_int()
      let cm = d[ds + 10].to_int()
      let fm = d[ds + 11].to_int()
      let il = d[ds + 12].to_int()
      if bd != 8 || cm != 0 || fm != 0 || il != 0 {
        return None
      }
      let ch = if ct == 0 {
        1
      } else if ct == 2 {
        3
      } else if ct == 3 {
        1
      } else if ct == 4 {
        2
      } else if ct == 6 {
        4
      } else {
        0
      }
      if ch == 0 {
        return None
      }
      let raw = h64 * (1L + w64 * ch.to_int64())
      if raw > PNG_MAX_RAW || w64 * h64 * 4L > PNG_MAX_RAW {
        return None
      }
      seen_ihdr = true
      width = w64.to_int()
      height = h64.to_int()
      color_type = ct
      channels = ch
      raw_len = raw
    } else if png_type_is(d, pos + 4, 80, 76, 84, 69) {
      // PLTE
      if !seen_ihdr || seen_plte {
        return None
      }
      if color_type == 3 {
        if len == 0 || len > 768 || len % 3 != 0 {
          return None
        }
        palette_entries = len / 3
        palette = FixedArray::make(len, b'\x00')
        let mut i = 0
        while i < len {
          palette[i] = d[ds + i]
          i += 1
        }
      }
      seen_plte = true
    } else if png_type_is(d, pos + 4, 116, 82, 78, 83) {
      // tRNS
      if !seen_ihdr || trns_len != 0 {
        return None
      }
      if color_type == 3 {
        if len == 0 || len > 256 {
          return None
        }
      } else if color_type == 0 {
        if len != 2 {
          return None
        }
      } else if color_type == 2 {
        if len != 6 {
          return None
        }
      } else {
        return None
      }
      trns = FixedArray::make(len, b'\x00')
      let mut i = 0
      while i < len {
        trns[i] = d[ds + i]
        i += 1
      }
      trns_len = len
    } else if png_type_is(d, pos + 4, 73, 68, 65, 84) {
      // IDAT（允许 0 长度分块；全空会在 zlib 解压时失败）
      if !seen_ihdr {
        return None
      }
      idat_total += len.to_int64()
      if idat_total > PNG_MAX_IDAT {
        return None
      }
      idat_spans.push({ start: ds, len, })
    } else if png_type_is(d, pos + 4, 73, 69, 78, 68) {
      // IEND
      if !seen_ihdr || len != 0 {
        return None
      }
      seen_iend = true
      break
    } else if (t0 & 0x20) == 0 {
      // 未知 critical 块：无法安全跳过
      return None
    }
    pos = de + 4
  }
  if !seen_ihdr || !seen_iend || idat_spans.length() == 0 {
    return None
  }
  if color_type == 3 && (!seen_plte || trns_len > palette_entries) {
    return None
  }
  let raw_size = raw_len.to_int()
  // 拼接 IDAT 压缩数据
  let comp = FixedArray::make(idat_total.to_int(), b'\x00')
  let mut coff = 0
  for span in idat_spans {
    let mut i = 0
    while i < span.len {
      comp[coff + i] = d[span.start + i]
      i += 1
    }
    coff += span.len
  }
  let compressed = Bytes::from_array(comp)
  let raw : Bytes = @zlib.decompress(compressed, max_output=raw_size) catch {
    _ => return None
  }
  if raw.length() != raw_size {
    return None
  }
  // 反过滤 + 转 RGBA8
  let row_bytes = width * channels
  let out : FixedArray[Byte] = FixedArray::make(width * height * 4, b'\x00')
  let mut prev : FixedArray[Byte] = FixedArray::make(row_bytes, b'\x00')
  let mut cur : FixedArray[Byte] = FixedArray::make(row_bytes, b'\x00')
  let mut y = 0
  while y < height {
    let rs = y * (row_bytes + 1)
    let ftype = raw[rs].to_int()
    if !png_unfilter_row(ftype, raw, rs, cur, prev, row_bytes, channels) {
      return None
    }
    if !png_store_row(
        color_type,
        cur,
        out,
        y * width * 4,
        width,
        palette,
        palette_entries,
        trns,
        trns_len,
      ) {
      return None
    }
    let tmp = prev
    prev = cur
    cur = tmp
    y += 1
  }
  Some({ width, height, pixels: out, })
}
