test "ppm header and bytes" {
  let c = @render.Canvas::new(2, 1)
  c.set_pixel(0, 0, @render.rgb(10, 20, 30))
  c.set_pixel(1, 0, @render.rgb(200, 100, 50))
  let ppm = c.to_ppm()
  let header = "P6\n2 1\n255\n"
  let hb = @utf8.encode(header)
  assert_eq(ppm.length(), hb.length() + 6)
  let raw = ppm.to_fixedarray()
  let bytes = @render.rgba_to_ppm(2, 1, c.pixels)
  assert_eq(bytes.length(), hb.length() + 6)
  let mut i = 0
  while i < hb.length() {
    assert_eq(raw[i].to_int(), hb[i].to_int())
    i += 1
  }
  assert_eq(raw[hb.length()].to_int(), 10)
  assert_eq(raw[hb.length() + 1].to_int(), 20)
  assert_eq(raw[hb.length() + 2].to_int(), 30)
  assert_eq(raw[hb.length() + 5].to_int(), 50)
}
