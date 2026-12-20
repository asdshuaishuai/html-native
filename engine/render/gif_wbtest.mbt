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
