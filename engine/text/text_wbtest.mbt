///|
fn le32(v : Int) -> Array[Byte] {
  [v.to_byte(), ((v >> 8) & 0xFF).to_byte(), ((v >> 16) & 0xFF).to_byte(), ((v >> 24) & 0xFF).to_byte()]
}

///|
test "decode_shape: header + glyphs" {
  let n = 2
  let total = 32 + n * 24
  let b : FixedArray[Byte] = FixedArray::make(total, 0)
  let put = fn(off : Int, v : Int) {
    let bs = le32(v)
    for i = 0; i < 4; i = i + 1 { b[off + i] = bs[i] }
  }
  put(0, n)
  put(4, 46 * 256)
  put(8, 11 * 256)
  put(12, 0)
  put(16, 23 * 256)
  put(32, 65)      // glyph_id
  put(36, 7)       // font_id
  put(40, 12 * 256) // advance
  put(44, 0)
  put(48, 0)
  put(52, 0)
  put(56, 66)
  put(60, 7)
  put(64, 11 * 256)
  put(68, 0)
  put(72, 0)
  put(76, 3)
  let run = decode_shape(b, total).unwrap()
  assert_eq(run.glyphs.length(), 2)
  assert_eq(run.ascent_q8, 46 * 256)
  assert_eq(run.descent_q8, 11 * 256)
  assert_eq(run.total_advance_q8, 23 * 256)
  assert_eq(run.glyphs[0].glyph_id, 65)
  assert_eq(run.glyphs[0].font_id, 7)
  assert_eq(run.glyphs[1].advance_q8, 11 * 256)
  assert_eq(run.glyphs[1].cluster, 3)
}

///|
test "decode_shape: rejects short/oversized" {
  let b : FixedArray[Byte] = FixedArray::make(10, 0)
  assert_true(decode_shape(b, 10) is None)
  let c : FixedArray[Byte] = FixedArray::make(32, 0)
  c[0] = 5
  assert_true(decode_shape(c, 32) is None)
}

///|
test "decode_glyph_bitmap" {
  let w = 3
  let h = 2
  let total = 16 + w * h
  let b : FixedArray[Byte] = FixedArray::make(total, 0)
  let put = fn(off : Int, v : Int) {
    let bs = le32(v)
    for i = 0; i < 4; i = i + 1 { b[off + i] = bs[i] }
  }
  put(0, w)
  put(4, h)
  put(8, 1)
  put(12, 9)
  for i = 0; i < 6; i = i + 1 { b[16 + i] = (i + 1).to_byte() }
  let bm = decode_glyph_bitmap(b, total).unwrap()
  assert_eq(bm.width, 3)
  assert_eq(bm.height, 2)
  assert_eq(bm.bearing_x, 1)
  assert_eq(bm.bearing_y, 9)
  assert_eq(bm.alpha[0].to_int(), 1)
  assert_eq(bm.alpha[5].to_int(), 6)
  assert_true(decode_glyph_bitmap(b, 16) is None)
}
