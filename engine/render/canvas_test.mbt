test "canvas fill clip and alpha" {
  let c = @render.Canvas::new(8, 8)
  c.clear(@render.rgb(0, 0, 0))
  c.fill_rect(0, 0, 8, 8, @render.rgb(20, 40, 60))
  assert_eq(c.get_pixel(3, 3).g, 40)
  c.push_clip(2, 2, 2, 2)
  c.fill_rect(0, 0, 8, 8, @render.rgb(255, 0, 0))
  assert_eq(c.get_pixel(1, 1).r, 20)
  assert_eq(c.get_pixel(2, 2).r, 255)
  assert_eq(c.get_pixel(3, 3).r, 255)
  assert_eq(c.get_pixel(4, 4).r, 20)
  c.pop_clip()
  c.fill_rect(0, 0, 1, 1, @render.rgb(7, 8, 9))
  assert_eq(c.get_pixel(0, 0).r, 7)
}

test "canvas alpha over blend" {
  let c = @render.Canvas::new(2, 1)
  c.clear(@render.transparent())
  c.fill_rect(0, 0, 1, 1, @render.rgba(255, 0, 0, 128))
  let p = c.get_pixel(0, 0)
  assert_eq(p.r, 255)
  assert_true(p.a >= 127 && p.a <= 129)
  c.set_pixel(1, 0, @render.rgb(0, 0, 255))
  c.fill_rect(1, 0, 1, 1, @render.rgba(255, 0, 0, 128))
  let q = c.get_pixel(1, 0)
  assert_true(q.r >= 127 && q.r <= 129)
  assert_true(q.b >= 126 && q.b <= 128)
  assert_eq(q.a, 255)
}

test "canvas round rect gradient and line" {
  let c = @render.Canvas::new(32, 32)
  c.clear(@render.rgb(0, 0, 0))
  c.fill_round_rect(4.0, 4.0, 24.0, 24.0, 8.0, @render.rgb(255, 255, 255))
  assert_eq(c.get_pixel(16, 16).r, 255)
  assert_eq(c.get_pixel(16, 5).r, 255)
  assert_true(c.get_pixel(4, 4).r < 128)
  let g = @render.Canvas::new(8, 1)
  g.clear(@render.rgb(0, 0, 0))
  g.fill_linear_gradient(0, 0, 8, 1, @render.rgb(0, 0, 0), @render.rgb(255, 0, 0), 90.0)
  let l = g.get_pixel(0, 0).r
  let m = g.get_pixel(4, 0).r
  let r = g.get_pixel(7, 0).r
  assert_true(l < 40)
  assert_true(m > 100 && m < 160)
  assert_true(r > 210)
  c.draw_line(0.0, 0.0, 31.0, 31.0, @render.rgb(0, 255, 0))
  assert_eq(c.get_pixel(16, 16).g, 255)
}

test "image sampling and blit" {
  let img = @render.Image::new(2, 1, @render.rgb(0, 0, 0))
  img.set_pixel(0, 0, @render.rgb(0, 0, 0))
  img.set_pixel(1, 0, @render.rgb(255, 0, 0))
  assert_eq(img.sample_nearest(0.25, 0.5).r, 0)
  assert_eq(img.sample_nearest(0.75, 0.5).r, 255)
  let mid = img.sample_bilinear(0.5, 0.5).r
  assert_true(mid >= 126 && mid <= 129)
  let c = @render.Canvas::new(4, 2)
  c.clear(@render.rgb(0, 0, 0))
  c.blit_image(img, 0, 0, 4, 2, @render.Filter::Nearest)
  assert_eq(c.get_pixel(0, 0).r, 0)
  assert_eq(c.get_pixel(3, 0).r, 255)
  let t = @render.Image::new(1, 1, @render.rgba(0, 255, 0, 0))
  c.fill_rect(0, 0, 1, 1, @render.rgb(10, 20, 30))
  c.blit_image(t, 0, 0, 1, 1, @render.Filter::Nearest)
  let p = c.get_pixel(0, 0)
  assert_eq(p.r, 10)
  assert_eq(p.g, 20)
  let wide = @render.Image::new(4, 1, @render.rgb(255, 255, 0))
  let c2 = @render.Canvas::new(2, 4)
  c2.clear(@render.rgb(0, 0, 0))
  c2.blit_image_cover(wide, 0, 0, 2, 4, @render.Filter::Nearest)
  assert_eq(c2.get_pixel(1, 2).r, 255)
}
