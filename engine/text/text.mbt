// engine/text — Phase 1 文本数据层（纯逻辑，可 native 测试）。
// 宿主 `hn:os/text` 的输出解码/键/度量；实际 FFI 在 cmd/engine。
// 约定见 engine/README.md 的 "`hn:os` ABI v0.3"。

pub(all) struct Glyph {
  glyph_id : Int
  font_id : Int
  advance_q8 : Int
  x_offset_q8 : Int
  y_offset_q8 : Int
  cluster : Int
}

pub(all) struct ShapedRun {
  glyphs : Array[Glyph]
  ascent_q8 : Int
  descent_q8 : Int
  line_gap_q8 : Int
  total_advance_q8 : Int
}

pub(all) struct GlyphBitmap {
  width : Int
  height : Int
  bearing_x : Int
  bearing_y : Int
  alpha : FixedArray[Byte]
}

fn rd_i32(buf : FixedArray[Byte], o : Int) -> Int {
  let a = buf[o].to_int() & 0xFF
  let b = buf[o + 1].to_int() & 0xFF
  let c = buf[o + 2].to_int() & 0xFF
  let d = buf[o + 3].to_int() & 0xFF
  a | (b << 8) | (c << 16) | (d << 24)
}

/// 解码 `hn:os/text shape` 输出：32B 头 + glyph_count*24B。
pub fn decode_shape(bytes : FixedArray[Byte], len : Int) -> ShapedRun? {
  if len < 32 {
    return None
  }
  let n = rd_i32(bytes, 0)
  if n < 0 || 32 + n * 24 > len {
    return None
  }
  let glyphs : Array[Glyph] = []
  let mut i = 0
  while i < n {
    let o = 32 + i * 24
    glyphs.push({
      glyph_id: rd_i32(bytes, o),
      font_id: rd_i32(bytes, o + 4),
      advance_q8: rd_i32(bytes, o + 8),
      x_offset_q8: rd_i32(bytes, o + 12),
      y_offset_q8: rd_i32(bytes, o + 16),
      cluster: rd_i32(bytes, o + 20),
    })
    i += 1
  }
  Some({
    glyphs,
    ascent_q8: rd_i32(bytes, 4),
    descent_q8: rd_i32(bytes, 8),
    line_gap_q8: rd_i32(bytes, 12),
    total_advance_q8: rd_i32(bytes, 16),
  })
}

/// 解码 `hn:os/text raster_glyph` 输出：16B 头 + width*height alpha。
pub fn decode_glyph_bitmap(bytes : FixedArray[Byte], len : Int) -> GlyphBitmap? {
  if len < 16 {
    return None
  }
  let w = rd_i32(bytes, 0)
  let h = rd_i32(bytes, 4)
  if w < 0 || h < 0 || w > 4096 || h > 4096 || 16 + w * h > len {
    return None
  }
  let alpha : FixedArray[Byte] = FixedArray::make(w * h, 0)
  let mut i = 0
  while i < w * h {
    alpha[i] = bytes[16 + i]
    i += 1
  }
  Some({
    width: w,
    height: h,
    bearing_x: rd_i32(bytes, 8),
    bearing_y: rd_i32(bytes, 12),
    alpha,
  })
}

pub fn shape_key(text : String, family : String, size_q8 : Int, weight : Int, italic : Bool) -> String {
  text + "\u{1F}" + family + "\u{1F}" + size_q8.to_string() + "\u{1F}" + weight.to_string() + "\u{1F}" + (if italic { "1" } else { "0" })
}

pub fn glyph_key(font_id : Int, glyph_id : Int, size_q8 : Int) -> String {
  font_id.to_string() + ":" + glyph_id.to_string() + ":" + size_q8.to_string()
}

/// 把固定数组字节转成 Bytes（供 utf8 解码/测试）。
pub fn bytes_of(arr : FixedArray[Byte]) -> Bytes {
  Bytes::from_array(arr)
}
