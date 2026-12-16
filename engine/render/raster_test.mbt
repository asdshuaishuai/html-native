test "raster single triangle z and color" {
  let c = @render.Canvas::new(64, 64)
  c.clear(@render.rgb(0, 0, 0))
  let vp = @render.Viewport::full(64, 64)
  let rz = @render.Rasterizer::new(c, vp)
  rz.cull = false
  let a = @render.RasterVertex::new()
  a.x = 8.0
  a.y = 8.0
  a.z = 0.5
  a.inv_w = 1.0
  let b = @render.RasterVertex::new()
  b.x = 56.0
  b.y = 8.0
  b.z = 0.5
  b.inv_w = 1.0
  let cc = @render.RasterVertex::new()
  cc.x = 8.0
  cc.y = 56.0
  cc.z = 0.5
  cc.inv_w = 1.0
  let mat = @render.Material::unlit(@render.rgb(255, 0, 0))
  let wrote = rz.draw_triangle(a, b, cc, mat)
  assert_true(wrote)
  assert_eq(c.get_pixel(20, 20).r, 255)
  assert_eq(c.get_pixel(0, 0).r, 0)
  assert_true(rz.pixels_covered > 0)
  assert_true(rz.pixels_shaded > 0)
  println("covered=" + rz.pixels_covered.to_string() + " shaded=" + rz.pixels_shaded.to_string())
}

fn mk_vert(x : Float, y : Float, z : Float) -> @render.RasterVertex {
  let v = @render.RasterVertex::new()
  v.x = x
  v.y = y
  v.z = z
  v.inv_w = 1.0
  v
}

test "raster depth occlusion" {
  let c = @render.Canvas::new(64, 64)
  c.clear(@render.rgb(0, 0, 0))
  let vp = @render.Viewport::full(64, 64)
  let rz = @render.Rasterizer::new(c, vp)
  let red = @render.Material::unlit(@render.rgb(255, 0, 0))
  let blue = @render.Material::unlit(@render.rgb(0, 0, 255))
  let _ = rz.draw_triangle(mk_vert(4.0, 4.0, 0.7), mk_vert(60.0, 4.0, 0.7), mk_vert(4.0, 60.0, 0.7), red)
  assert_eq(c.get_pixel(10, 10).r, 255)
  let _ = rz.draw_triangle(mk_vert(20.0, 20.0, 0.3), mk_vert(60.0, 20.0, 0.3), mk_vert(20.0, 60.0, 0.3), blue)
  assert_eq(c.get_pixel(30, 30).b, 255)
  assert_eq(c.get_pixel(30, 30).r, 0)
  let _ = rz.draw_triangle(mk_vert(4.0, 4.0, 0.8), mk_vert(60.0, 4.0, 0.8), mk_vert(4.0, 60.0, 0.8), red)
  assert_eq(c.get_pixel(30, 30).b, 255)
  assert_eq(c.get_pixel(30, 30).r, 0)
}

test "raster backface culling" {
  let c = @render.Canvas::new(64, 64)
  c.clear(@render.rgb(0, 0, 0))
  let vp = @render.Viewport::full(64, 64)
  let rz = @render.Rasterizer::new(c, vp)
  rz.cull = true
  let m = @render.Material::unlit(@render.rgb(0, 255, 0))
  let _ = rz.draw_triangle(mk_vert(8.0, 8.0, 0.5), mk_vert(56.0, 8.0, 0.5), mk_vert(8.0, 56.0, 0.5), m)
  assert_eq(c.get_pixel(20, 20).g, 0)
  assert_eq(rz.tris_culled, 1)
  let _ = rz.draw_triangle(mk_vert(8.0, 8.0, 0.5), mk_vert(8.0, 56.0, 0.5), mk_vert(56.0, 8.0, 0.5), m)
  assert_eq(c.get_pixel(20, 20).g, 255)
}

test "raster texture uv mapping" {
  let tex = @render.Image::new(2, 2, @render.rgb(0, 0, 0))
  tex.set_pixel(0, 0, @render.rgb(255, 0, 0))
  tex.set_pixel(1, 0, @render.rgb(0, 255, 0))
  tex.set_pixel(0, 1, @render.rgb(0, 0, 255))
  tex.set_pixel(1, 1, @render.rgb(255, 255, 255))
  let c = @render.Canvas::new(64, 64)
  c.clear(@render.rgb(0, 0, 0))
  let vp = @render.Viewport::full(64, 64)
  let rz = @render.Rasterizer::new(c, vp)
  let mat = @render.Material::textured(tex, @render.Filter::Bilinear)
  let tl = mk_vert(0.0, 0.0, 0.5)
  tl.u = 0.0
  tl.v = 0.0
  let tr = mk_vert(64.0, 0.0, 0.5)
  tr.u = 1.0
  tr.v = 0.0
  let br = mk_vert(64.0, 64.0, 0.5)
  br.u = 1.0
  br.v = 1.0
  let bl = mk_vert(0.0, 64.0, 0.5)
  bl.u = 0.0
  bl.v = 1.0
  rz.cull = false
  let _ = rz.draw_triangle(tl, bl, br, mat)
  let _ = rz.draw_triangle(tl, br, tr, mat)
  let p_tl = c.get_pixel(4, 4)
  assert_true(p_tl.r > 200 && p_tl.g < 60)
  let p_tr = c.get_pixel(59, 4)
  assert_true(p_tr.g > 200 && p_tr.r < 60)
  let p_bl = c.get_pixel(4, 59)
  assert_true(p_bl.b > 200 && p_bl.r < 60)
  let p_br = c.get_pixel(59, 59)
  assert_true(p_br.r > 200 && p_br.g > 200 && p_br.b > 200)
}

test "raster lighting direction lambert" {
  let vp = @render.Viewport::full(32, 32)
  let mat = @render.Material::new(@render.rgb(255, 128, 0))
  mat.specular = 0.0
  // 法线 +Z、光源 +Z → 亮
  let c = @render.Canvas::new(32, 32)
  c.clear(@render.rgb(0, 0, 0))
  let rz = @render.Rasterizer::new(c, vp)
  rz.lighting = @render.Lighting::new(0.0, 0.0, 0.0).with_dirs([
    @render.DirLight::new(0.0, 0.0, 1.0, 1.0, 1.0, 1.0),
  ])
  let a = mk_vert(2.0, 2.0, 0.5)
  let b = mk_vert(30.0, 2.0, 0.5)
  let cc = mk_vert(2.0, 30.0, 0.5)
  a.nx = 0.0
  a.ny = 0.0
  a.nz = 1.0
  b.nx = 0.0
  b.ny = 0.0
  b.nz = 1.0
  cc.nx = 0.0
  cc.ny = 0.0
  cc.nz = 1.0
  let _ = rz.draw_triangle(a, b, cc, mat)
  let bright = c.get_pixel(8, 8)
  assert_true(bright.r > 240)
  assert_true(bright.g > 120 && bright.g < 136)
  // 法线 -Z、光 +Z、环境光 0 → 黑
  let c2 = @render.Canvas::new(32, 32)
  c2.clear(@render.rgb(0, 0, 0))
  let rz2 = @render.Rasterizer::new(c2, vp)
  rz2.lighting = @render.Lighting::new(0.0, 0.0, 0.0).with_dirs([
    @render.DirLight::new(0.0, 0.0, 1.0, 1.0, 1.0, 1.0),
  ])
  let a2 = mk_vert(2.0, 2.0, 0.5)
  let b2 = mk_vert(30.0, 2.0, 0.5)
  let c3 = mk_vert(2.0, 30.0, 0.5)
  a2.nx = 0.0
  a2.ny = 0.0
  a2.nz = -1.0
  b2.nx = 0.0
  b2.ny = 0.0
  b2.nz = -1.0
  c3.nx = 0.0
  c3.ny = 0.0
  c3.nz = -1.0
  let _ = rz2.draw_triangle(a2, b2, c3, mat)
  assert_eq(c2.get_pixel(8, 8).r, 0)
  // 法线 +X（与光垂直）、环境光 0.2 → 仅环境光 ≈ 51
  let c4 = @render.Canvas::new(32, 32)
  c4.clear(@render.rgb(0, 0, 0))
  let rz3 = @render.Rasterizer::new(c4, vp)
  rz3.lighting = @render.Lighting::new(0.2, 0.2, 0.2).with_dirs([
    @render.DirLight::new(0.0, 0.0, 1.0, 1.0, 1.0, 1.0),
  ])
  let a4 = mk_vert(2.0, 2.0, 0.5)
  let b4 = mk_vert(30.0, 2.0, 0.5)
  let c5 = mk_vert(2.0, 30.0, 0.5)
  a4.nx = 1.0
  a4.ny = 0.0
  a4.nz = 0.0
  b4.nx = 1.0
  b4.ny = 0.0
  b4.nz = 0.0
  c5.nx = 1.0
  c5.ny = 0.0
  c5.nz = 0.0
  let _ = rz3.draw_triangle(a4, b4, c5, mat)
  let amb = c4.get_pixel(8, 8)
  assert_true(amb.r >= 50 && amb.r <= 53)
}

test "raster alpha blending" {
  let c = @render.Canvas::new(32, 32)
  c.clear(@render.rgb(0, 0, 255))
  let vp = @render.Viewport::full(32, 32)
  let rz = @render.Rasterizer::new(c, vp)
  let mat = @render.Material::unlit(@render.rgba(255, 0, 0, 128))
  let _ = rz.draw_triangle(mk_vert(2.0, 2.0, 0.5), mk_vert(30.0, 2.0, 0.5), mk_vert(2.0, 30.0, 0.5), mat)
  let p = c.get_pixel(8, 8)
  assert_true(p.r >= 127 && p.r <= 129)
  assert_true(p.b >= 126 && p.b <= 128)
  assert_eq(p.a, 255)
  assert_true(rz.pixels_blended > 0)
}
