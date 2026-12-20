///|
test "gif: decode first frame of anim-demo" {
  let bytes = png_test_read_asset("examples/assets/anim-demo.gif")
  if bytes.length() == 0 {
    return
  }
  let img = Image::from_gif(bytes)
  match img {
    Some(im) => {
      assert_true(im.width > 0 && im.height > 0)
      let mut ink = 0
      let mut i = 0
      while i < im.width * im.height * 4 {
        if im.pixels[i + 3].to_int() > 0 { ink += 1 }
        i += 4
      }
      assert_true(ink > 0)
    }
    None => fail("GIF decode failed")
  }
}

///|
test "gif: anim-demo 8 frames / 70ms / frames differ" {
  let bytes = png_test_read_asset("examples/assets/anim-demo.gif")
  if bytes.length() == 0 {
    return
  }
  match gif_anim(bytes) {
    Some(a) => {
      assert_eq(a.frames.length(), 8)
      assert_eq(a.delays[0], 70)
      let mut diff = 0
      let f0 = a.frames[0]
      let f1 = a.frames[1]
      let mut i = 0
      while i < f0.pixels.length() {
        if f0.pixels[i] != f1.pixels[i] { diff += 1 }
        i += 1
      }
      assert_true(diff > 0)
    }
    None => fail("GIF anim decode failed")
  }
}
