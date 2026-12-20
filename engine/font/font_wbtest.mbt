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

///|
test "glyph points + raster Arial A" {
  let b = font_test_read_file("/System/Library/Fonts/Supplemental/Arial.ttf")
  if b.length() == 0 {
    return
  }
  let f = Font::parse(b).unwrap()
  let pts = f.glyph_points('A'.to_int()).unwrap()
  assert_true(pts.length() >= 1)
  assert_true(pts[0].length() >= 3)
  let g = f.raster_glyph('A'.to_int(), 32.0).unwrap()
  assert_true(g.width > 8 && g.width < 40)
  assert_true(g.height > 10 && g.height < 40)
  assert_true(g.bearing_y > 0)
  let mut ink = 0
  for i = 0; i < g.alpha.length(); i = i + 1 {
    if g.alpha[i].to_int() > 128 {
      ink += 1
    }
  }
  assert_true(ink > 30)
  // 空格无轮廓/空字形
  assert_true(f.raster_glyph(' '.to_int(), 32.0) is None)
  // 复合字形 É (U+00C9)：Arial 用 A + acute 复合；应解析出轮廓并光栅出墨
  let comp = f.glyph_points(0x00C9).unwrap()
  assert_true(comp.length() >= 2)
  let ge = f.raster_glyph(0x00C9, 32.0).unwrap()
  let mut ink_e = 0
  for i = 0; i < ge.alpha.length(); i = i + 1 {
    if ge.alpha[i].to_int() > 128 {
      ink_e += 1
    }
  }
  assert_true(ink_e > 30)
}

///|
test "kern table pair AV negative + measure shorter" {
  let b = font_test_read_file("/System/Library/Fonts/Supplemental/Arial.ttf")
  if b.length() == 0 {
    return
  }
  let f = Font::parse(b).unwrap()
  let k = f.kern_cp('A'.to_int(), 'V'.to_int())
  assert_true(k < 0)
  let a = f.advance('A'.to_int()).unwrap()
  let v = f.advance('V'.to_int()).unwrap()
  let no_kern = (a + v).to_double() * 16.0 / f.units_per_em().to_double()
  let with_kern = f.measure("AV", 16.0)
  assert_true(with_kern < no_kern - 0.01)
}

///|
test "GPOS kern: Noto format2 AV (-18) + format1 slash/igrave (12)" {
  let b = font_test_read_file("../assets/fonts/NotoSansSC-Regular.ttf")
  if b.length() == 0 {
    return
  }
  let f = Font::parse(b).unwrap()
  assert_eq(f.kern_cp('A'.to_int(), 'V'.to_int()), -18)
  assert_eq(f.kern_cp('/'.to_int(), 0xEC), 12)
  let a = f.advance('A'.to_int()).unwrap()
  let v = f.advance('V'.to_int()).unwrap()
  let no_kern = (a + v).to_double() * 16.0 / f.units_per_em().to_double()
  let with_kern = f.measure("AV", 16.0)
  assert_true(with_kern < no_kern - 0.01)
}

///|
test "CFF/OTF STIXGeneral: parse + raster A" {
  let b = font_test_read_file("/System/Library/Fonts/Supplemental/STIXGeneral.otf")
  if b.length() == 0 {
    return
  }
  let f = Font::parse(b).unwrap()
  assert_true(f.cff_has)
  let g = f.raster_glyph('A'.to_int(), 32.0).unwrap()
  assert_true(g.width > 0 && g.height > 0)
  let mut ink = 0
  for i = 0; i < g.alpha.length(); i = i + 1 {
    if g.alpha[i].to_int() > 0 { ink += 1 }
  }
  assert_true(ink > 30)
}

///|
test "CFF CID: Noto CJK subset parse + raster 你" {
  let b = font_test_read_file("../demos/font-wasm/NotoSansCJKsc-sub.otf")
  if b.length() == 0 {
    return
  }
  let f = Font::parse(b).unwrap()
  assert_true(f.cff_has)
  assert_true(f.cff_fdselect_off >= 0)
  let g = f.raster_glyph('你'.to_int(), 32.0).unwrap()
  assert_true(g.width > 0 && g.height > 0)
  let mut ink = 0
  for i = 0; i < g.alpha.length(); i = i + 1 {
    if g.alpha[i].to_int() > 0 { ink += 1 }
  }
  assert_true(ink > 30)
}

///|
test "GSUB liga: STIX f+i -> fi" {
  let b = font_test_read_file("/System/Library/Fonts/Supplemental/STIXGeneral.otf")
  if b.length() == 0 {
    return
  }
  let f = Font::parse(b).unwrap()
  let fg = f.glyph_id('f'.to_int())
  let ig = f.glyph_id('i'.to_int())
  let (lg, n) = f.ligature(fg, [ig])
  assert_eq(n, 2)
  assert_true(lg > 0 && lg != fg && lg != ig)
  assert_true(f.advance_gid(lg) is Some(_))
}
