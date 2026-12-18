///|
#cfg(any(target="native", target="llvm"))
#borrow(path)
extern "C" fn font_test_open(path : Bytes, flags : Int32) -> Int32 = "open"

///|
#cfg(any(target="native", target="llvm"))
#borrow(buf)
extern "C" fn font_test_read(fd : Int32, buf : FixedArray[Byte], len : Int32) -> Int32 = "read"

///|
#cfg(any(target="native", target="llvm"))
extern "C" fn font_test_close(fd : Int32) -> Int32 = "close"

///|
#cfg(any(target="native", target="llvm"))
fn font_test_read_file(path : String) -> Bytes {
  let p = @utf8.encode(path)
  let fd = font_test_open(p, 0)
  if fd < 0 {
    return Bytes::make(0, b'\x00')
  }
  let acc : Array[Byte] = []
  let chunk : FixedArray[Byte] = FixedArray::make(65536, b'\x00')
  let mut go = true
  while go {
    let n = font_test_read(fd, chunk, 65536)
    if n <= 0 {
      go = false
    } else {
      let mut i = 0
      while i < n {
        acc.push(chunk[i])
        i += 1
      }
    }
  }
  let _ = font_test_close(fd)
  let arr : FixedArray[Byte] = FixedArray::make(acc.length(), b'\x00')
  for i = 0; i < acc.length(); i = i + 1 {
    arr[i] = acc[i]
  }
  Bytes::from_array(arr)
}

///|
test "ttf parse Arial metrics/cmap/advance" {
  let b = font_test_read_file("/System/Library/Fonts/Supplemental/Arial.ttf")
  if b.length() == 0 {
    return // 非 macOS / 无 Arial：跳过
  }
  let f = Font::parse(b).unwrap()
  assert_eq(f.units_per_em(), 2048)
  assert_true(f.ascent() > 1000)
  assert_true(f.descent() < 0)
  let ga = f.glyph_id('A'.to_int())
  assert_true(ga > 0)
  assert_eq(f.advance('A'.to_int()), Some(1366))
  assert_true(f.advance(0x4E2D) is None || f.glyph_id(0x4E2D) >= 0)
  let w = f.measure("Hello", 16.0)
  assert_true(w > 30.0 && w < 50.0)
  assert_true(f.measure("中", 16.0) > 0.0)
}

///|
test "ttf parse rejects garbage" {
  assert_true(Font::parse(Bytes::make(4, b'\x00')) is None)
  assert_true(Font::parse(Bytes::make(64, b'\x00')) is None)
  let b = font_test_read_file("/System/Library/Fonts/Supplemental/Arial.ttf")
  if b.length() > 0 {
    // 截断到 100 字节应解析失败（表越界）
    let cut : FixedArray[Byte] = FixedArray::make(100, b'\x00')
    for i = 0; i < 100; i = i + 1 {
      cut[i] = b[i]
    }
    assert_true(Font::parse(Bytes::from_array(cut)) is None)
  }
}
