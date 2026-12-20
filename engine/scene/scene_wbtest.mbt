// scene 白盒测试：数学 / 相机 / 网格 / 场景渲染 / 伪 3D / CSS 3D / 纹理 / PPM 往返。

fn near(a : Float, b : Float, eps : Float) -> Bool {
  (a - b).abs() < eps
}

test "math vectors and matrices" {
  let a = vec3(1.0, 2.0, 3.0)
  let b = vec3(0.5, -1.0, 2.0)
  assert_true(near(a.add(b).x, 1.5, 0.0001))
  assert_true(near(a.sub(b).z, 1.0, 0.0001))
  assert_true(near(a.dot(b), 0.5 - 2.0 + 6.0, 0.0001))
  let cr = vec3(1.0, 0.0, 0.0).cross(vec3(0.0, 1.0, 0.0))
  assert_true(near(cr.z, 1.0, 0.0001))
  assert_true(near(vec3(3.0, 4.0, 0.0).length(), 5.0, 0.0001))
  let i = mat4_identity()
  let p = i.transform_point(vec3(2.0, 3.0, 4.0))
  assert_true(near(p.x, 2.0, 0.0001) && near(p.y, 3.0, 0.0001) && near(p.z, 4.0, 0.0001))
  let t = mat4_translate(10.0, -2.0, 0.5)
  let q = t.transform_point(vec3(1.0, 1.0, 1.0))
  assert_true(near(q.x, 11.0, 0.0001) && near(q.y, -1.0, 0.0001) && near(q.z, 1.5, 0.0001))
  let rz = mat4_rotate_z(90.0)
  let r = rz.transform_point(vec3(1.0, 0.0, 0.0))
  assert_true(near(r.x, 0.0, 0.0001) && near(r.y, 1.0, 0.0001))
  let ry = mat4_rotate_y(90.0)
  let r2 = ry.transform_point(vec3(1.0, 0.0, 0.0))
  assert_true(near(r2.x, 0.0, 0.0001) && near(r2.z, -1.0, 0.0001))
  let rx = mat4_rotate_x(90.0)
  let r3 = rx.transform_point(vec3(0.0, 1.0, 0.0))
  assert_true(near(r3.y, 0.0, 0.0001) && near(r3.z, 1.0, 0.0001))
  let ts = mat4_mul(mat4_translate(5.0, 0.0, 0.0), mat4_scale(2.0, 2.0, 2.0))
  let s = ts.transform_point(vec3(1.0, 0.0, 0.0))
  assert_true(near(s.x, 7.0, 0.0001))
  let ab = mat4_mul(mat4_rotate_z(30.0), mat4_translate(1.0, 2.0, 3.0))
  let v = vec3(0.25, -0.5, 1.0)
  let v1 = ab.transform_point(v)
  let v2 = mat4_rotate_z(30.0).transform_point(mat4_translate(1.0, 2.0, 3.0).transform_point(v))
  assert_true(near(v1.x, v2.x, 0.0001) && near(v1.y, v2.y, 0.0001))
  let trs = mat4_trs(vec3(1.0, 2.0, 3.0), vec3(0.0, 0.0, 0.0), vec3(2.0, 2.0, 2.0))
  let tp = trs.transform_point(vec3(1.0, 0.0, 0.0))
  assert_true(near(tp.x, 3.0, 0.0001) && near(tp.y, 2.0, 0.0001))
  let nm = mat4_scale(2.0, 1.0, 1.0).normal_matrix()
  let n = nm.transform_dir(vec3(1.0, 1.0, 0.0)).normalize()
  assert_true(near(n.x, 0.4472136, 0.001))
  assert_true(near(n.y, 0.8944272, 0.001))
}

test "camera lookat projection and orbit" {
  let cam = Camera::perspective(vec3(0.0, 0.0, 5.0), vec3(0.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), 90.0, 1.0, 10.0)
  let view = cam.view()
  let origin_view = view.transform_point(vec3(0.0, 0.0, 0.0))
  assert_true(near(origin_view.z, -5.0, 0.001))
  let side = view.transform_point(vec3(1.0, 0.0, 0.0))
  assert_true(near(side.x, 1.0, 0.001) && near(side.z, -5.0, 0.001))
  let m = cam.view_proj(1.0)
  let c0 = m.transform_vec4(vec4(0.0, 0.0, 0.0, 1.0))
  assert_true(near(c0.x / c0.w, 0.0, 0.001))
  assert_true(near(c0.y / c0.w, 0.0, 0.001))
  let c1 = m.transform_vec4(vec4(5.0, 0.0, 0.0, 1.0))
  assert_true(near(c1.x / c1.w, 1.0, 0.002))
  let z0 = c0.z / c0.w
  assert_true(z0 > 0.0 && z0 < 1.0)
  // 相机在 z=5：near=1 → 世界 z=4；far=10 → 世界 z=-5
  let cn = m.transform_vec4(vec4(0.0, 0.0, 4.0, 1.0))
  let cf = m.transform_vec4(vec4(0.0, 0.0, -5.0, 1.0))
  assert_true(near(cn.z / cn.w, 0.0, 0.001))
  assert_true(near(cf.z / cf.w, 1.0, 0.001))
  let oc = Camera::ortho(vec3(0.0, 0.0, 5.0), vec3(0.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), 2.0, 0.1, 20.0)
  let om = oc.view_proj(2.0)
  let o1 = om.transform_vec4(vec4(1.0, 0.0, 0.0, 1.0))
  let o2 = om.transform_vec4(vec4(1.0, 0.0, -3.0, 1.0))
  assert_true(near(o1.x / o1.w, o2.x / o2.w, 0.001))
  let orbc = Camera::orbit(vec3(0.0, 0.0, 0.0), 4.0, 0.0, 0.0, 45.0)
  assert_true(near(orbc.eye.z, 4.0, 0.001))
  assert_true(near(orbc.eye.x, 0.0, 0.001))
  let orbc2 = Camera::orbit(vec3(0.0, 0.0, 0.0), 4.0, 90.0, 0.0, 45.0)
  assert_true(near(orbc2.eye.x, 4.0, 0.001))
  assert_true(near(orbc2.eye.z, 0.0, 0.001))
  let d = orbc2.eye.sub(vec3(0.0, 0.0, 0.0)).length()
  assert_true(near(d, 4.0, 0.001))
  assert_true(near(anim_spin(2.0, 30.0), 60.0, 0.001))
  assert_true(near(anim_sway(0.0, 10.0, 1.0, 90.0), 10.0, 0.001))
}

test "mesh builders" {
  let pl = Mesh::plane(2.0, 2.0, 4, 3)
  assert_eq(pl.vertex_count(), 5 * 4)
  assert_eq(pl.triangle_count(), 4 * 3 * 2)
  assert_true(near(pl.normals[2], 1.0, 0.001))
  let mut top_v : Float = 10.0
  let mut bot_v : Float = -10.0
  let mut i = 0
  while i < pl.vertex_count() {
    if pl.positions[i * 3 + 1] > 0.0 {
      top_v = top_v.min(pl.uvs[i * 2 + 1])
    }
    if pl.positions[i * 3 + 1] < 0.0 {
      bot_v = bot_v.max(pl.uvs[i * 2 + 1])
    }
    i += 1
  }
  assert_true(near(top_v, 0.0, 0.001))
  assert_true(near(bot_v, 1.0, 0.001))
  let bx = Mesh::box(1.0, 2.0, 3.0)
  assert_eq(bx.vertex_count(), 24)
  assert_eq(bx.triangle_count(), 12)
  let sp = Mesh::sphere(1.0, 12, 8)
  assert_eq(sp.vertex_count(), 13 * 9)
  assert_eq(sp.triangle_count(), 12 * 8 * 2)
  let mut j = 0
  while j < sp.vertex_count() {
    let nx = sp.normals[j * 3]
    let ny = sp.normals[j * 3 + 1]
    let nz = sp.normals[j * 3 + 2]
    assert_true(near((nx * nx + ny * ny + nz * nz).sqrt(), 1.0, 0.01))
    j += 1
  }
  let cy = Mesh::cylinder(0.5, 2.0, 8)
  assert_eq(cy.triangle_count(), 32)
  let gr = Mesh::grid(4.0, 3)
  assert_eq(gr.vertex_count(), 16)
  assert_eq(gr.triangle_count(), 18)
  assert_true(near(gr.normals[1], 1.0, 0.001))
  let moved = pl.transform(mat4_translate(2.0, 0.0, 0.0))
  assert_true(near(moved.positions[0], -1.0 + 2.0, 0.001))
  let tri = Mesh::from_arrays(
    [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0],
    [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
    [0.0, 0.0, 1.0, 0.0, 0.0, 1.0],
    [0, 1, 2],
  )
  tri.recompute_normals()
  assert_true(near(tri.normals[2], 1.0, 0.001))
}

test "scene render textured quad and depth" {
  let tex = @render.Image::new(2, 2, @render.rgb(0, 0, 0))
  tex.set_pixel(0, 0, @render.rgb(255, 0, 0))
  tex.set_pixel(1, 0, @render.rgb(0, 255, 0))
  tex.set_pixel(0, 1, @render.rgb(0, 0, 255))
  tex.set_pixel(1, 1, @render.rgb(255, 255, 255))
  let c = @render.Canvas::new(64, 64)
  c.clear(@render.rgb(0, 0, 0))
  let cam = Camera::perspective(vec3(0.0, 0.0, 3.0), vec3(0.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), 45.0, 0.1, 10.0)
  let s = Scene::new(cam)
  s.background = @render.hex(0x000000)
  let mat = @render.Material::textured(tex, @render.Filter::Bilinear)
  let _ = s.add_node(Mesh::plane(2.0, 2.0, 1, 1), mat, mat4_identity())
  let st = render_scene(c, s, @render.Viewport::full(64, 64))
  assert_eq(st.tris_submitted, 2)
  assert_true(st.pixels_covered > 1000)
  let mid = c.get_pixel(32, 32)
  assert_true(mid.r > 110 && mid.r < 145)
  assert_true(mid.g > 110 && mid.g < 145)
  assert_true(mid.b > 110 && mid.b < 145)
  let tl = c.get_pixel(20, 20)
  assert_true(tl.r > 180 && tl.g < 90)
  let tr = c.get_pixel(44, 20)
  assert_true(tr.g > 180 && tr.r < 90)
  let bl = c.get_pixel(20, 44)
  assert_true(bl.b > 180 && bl.r < 90)
  let br = c.get_pixel(44, 44)
  assert_true(br.r > 180 && br.g > 180 && br.b > 180)
  let c2 = @render.Canvas::new(64, 64)
  c2.clear(@render.rgb(0, 0, 0))
  let s2 = Scene::new(cam)
  s2.background = @render.hex(0x000000)
  let red = @render.Material::unlit(@render.rgb(255, 0, 0))
  let blue = @render.Material::unlit(@render.rgb(0, 0, 255))
  let _ = s2.add_node(Mesh::plane(2.0, 2.0, 1, 1), blue, mat4_translate(0.0, 0.0, -1.0))
  let _ = s2.add_node(Mesh::plane(2.0, 2.0, 1, 1), red, mat4_translate(0.0, 0.0, 0.0))
  let _ = render_scene(c2, s2, @render.Viewport::full(64, 64))
  assert_eq(c2.get_pixel(32, 32).r, 255)
  assert_eq(c2.get_pixel(32, 32).b, 0)
  let c3 = @render.Canvas::new(96, 64)
  c3.clear(@render.rgb(255, 0, 255))
  let s3 = Scene::new(cam)
  s3.background = @render.hex(0x000000)
  let _ = s3.add_node(Mesh::plane(2.0, 2.0, 1, 1), red, mat4_identity())
  let _ = render_scene(c3, s3, @render.Viewport::new(32, 16, 32, 32))
  assert_eq(c3.get_pixel(1, 1).r, 255)
  assert_eq(c3.get_pixel(1, 1).g, 0)
}

test "pseudo3d tilt card renders inside viewport only" {
  let c = @render.Canvas::new(200, 160)
  c.clear(@render.rgb(255, 0, 255))
  let vp = @render.Viewport::new(20, 10, 160, 120)
  let o = TiltCardOpts::new(vp)
  o.image = Some(make_demo_art(80, 50, 1))
  o.layers = 1
  o.background = @render.transparent()
  let st = render_tilt_card(c, o)
  assert_eq(st.tris_submitted, 4)
  assert_true(st.pixels_covered > 2000)
  let out_px = c.get_pixel(2, 2)
  assert_eq(out_px.r, 255)
  assert_eq(out_px.g, 0)
  assert_eq(out_px.b, 255)
  let mid = c.get_pixel(100, 70)
  assert_true(!(mid.r == 255 && mid.g == 0 && mid.b == 255))
  let o2 = TiltCardOpts::new(vp)
  o2.image = Some(make_demo_art(80, 50, 1))
  o2.layers = 1
  o2.surface = Some(make_card_surface(o2))
  let st2 = render_tilt_card(c, o2)
  assert_true(st2.pixels_covered > 1000)
}

test "pseudo3d image mesh" {
  let c = @render.Canvas::new(160, 120)
  c.clear(@render.rgb(255, 0, 255))
  let vp = @render.Viewport::new(10, 10, 140, 100)
  let o = ImageMeshOpts::new(vp)
  o.image = Some(make_demo_art(64, 48, 3))
  o.grid_x = 8
  o.grid_y = 6
  o.wave_amp = 0.12
  o.lit = false
  o.background = @render.transparent()
  let st = render_image_mesh(c, o)
  assert_eq(st.tris_submitted, 8 * 6 * 2)
  assert_true(st.pixels_covered > 3000)
  assert_eq(c.get_pixel(2, 2).r, 255)
  assert_eq(c.get_pixel(2, 2).b, 255)
  let mid = c.get_pixel(80, 60)
  assert_true(!(mid.r == 255 && mid.g == 0 && mid.b == 255))
  let c2 = @render.Canvas::new(160, 120)
  c2.clear(@render.rgb(255, 0, 255))
  let o2 = ImageMeshOpts::new(@render.Viewport::new(40, 30, 80, 60))
  o2.image = Some(@render.Image::new(64, 48, @render.rgb(20, 30, 40)))
  o2.grid_x = 4
  o2.grid_y = 3
  o2.lit = false
  o2.background = @render.hex(0x0B0E13)
  let _ = render_image_mesh(c2, o2)
  assert_eq(c2.get_pixel(20, 20).r, 255)
  assert_eq(c2.get_pixel(20, 20).b, 255)
  assert_true(c2.get_pixel(80, 60).r < 100)
}

test "pseudo3d cube six faces and culling" {
  let faces : Array[@render.Image] = [
    @render.Image::new(8, 8, @render.rgb(255, 0, 0)),
    @render.Image::new(8, 8, @render.rgb(0, 255, 0)),
    @render.Image::new(8, 8, @render.rgb(0, 0, 255)),
    @render.Image::new(8, 8, @render.rgb(255, 255, 0)),
    @render.Image::new(8, 8, @render.rgb(0, 255, 255)),
    @render.Image::new(8, 8, @render.rgb(255, 255, 255)),
  ]
  let c = @render.Canvas::new(96, 96)
  c.clear(@render.rgb(20, 20, 20))
  let o = CubeOpts::new(@render.Viewport::full(96, 96))
  o.faces = faces
  o.rotate_x = 0.0
  o.rotate_y = 0.0
  o.rotate_z = 0.0
  o.lit = false
  o.cull = true
  o.background = @render.transparent()
  let st = render_cube(c, o)
  assert_eq(st.tris_submitted, 12)
  assert_eq(st.tris_culled, 10)
  let mid = c.get_pixel(48, 48)
  assert_eq(mid.r, 255)
  assert_true(mid.g < 20 && mid.b < 20)
  let o2 = CubeOpts::new(@render.Viewport::full(96, 96))
  o2.faces = faces
  o2.rotate_x = -22.0
  o2.rotate_y = -32.0
  o2.lit = false
  o2.cull = true
  o2.background = @render.hex(0x101010)
  let st2 = render_cube(c, o2)
  assert_eq(st2.tris_culled, 6)
  assert_true(st2.pixels_covered > 1000)
}

test "css3d matrix projection hit test and layer render" {
  let ps = css_perspective(1000.0)
  let sp = css_screen_point(ps, 10.0, 0.0, 500.0)
  assert_true(near(sp.x, 20.0, 0.001))
  assert_true(near(sp.z, 0.5, 0.001))
  let ry = css_rotate_y(90.0)
  let rp = ry.transform_point(vec3(1.0, 0.0, 0.0))
  assert_true(near(rp.x, 0.0, 0.001) && near(rp.z, -1.0, 0.001))
  let rx = css_rotate_x(90.0)
  let rp2 = rx.transform_point(vec3(0.0, 1.0, 0.0))
  assert_true(near(rp2.z, 1.0, 0.001))
  let m = css_layer_matrix(50.0, 40.0, 100.0, 50.0, mat4_identity(), 0.0, 0.0, 0.0, 50.0, 25.0)
  let p0 = css_screen_point(m, 0.0, 0.0, 0.0)
  assert_true(near(p0.x, 50.0, 0.001) && near(p0.y, 40.0, 0.001))
  assert_true(css_hit_test(m, 100.0, 50.0, 60.0, 50.0))
  assert_true(!css_hit_test(m, 100.0, 50.0, 10.0, 10.0))
  let m2 = css_layer_matrix(50.0, 40.0, 100.0, 60.0, css_rotate_y(20.0), 800.0, 100.0, 70.0, 50.0, 30.0)
  assert_true(css_hit_test(m2, 100.0, 60.0, 100.0, 70.0))
  assert_true(!css_hit_test(m2, 100.0, 60.0, 5.0, 5.0))
  let m3 = css_layer_matrix(0.0, 0.0, 100.0, 60.0, css_rotate_y(20.0), 800.0, 50.0, 30.0, 50.0, 30.0)
  let d_front = css_depth(m3, 0.0, 30.0)
  let d_back = css_depth(m3, 100.0, 30.0)
  assert_true(d_front > d_back)
  let c = @render.Canvas::new(200, 160)
  c.clear(@render.rgb(255, 0, 255))
  let img = @render.Image::new(40, 20, @render.rgb(255, 0, 0))
  let st = render_css_image_layer(
    c, img, @render.Viewport::full(200, 160), 50.0, 40.0, 100.0, 60.0,
    css_rotate_y(20.0), 800.0, 100.0, 70.0, 50.0, 30.0,
  )
  assert_true(st.tris_submitted >= 2)
  assert_true(st.pixels_covered > 1000)
  let mid = c.get_pixel(100, 70)
  assert_true(mid.r > 240 && mid.g < 15 && mid.b < 15)
  let far = c.get_pixel(2, 2)
  assert_eq(far.r, 255)
  assert_eq(far.g, 0)
  assert_eq(far.b, 255)
}

test "textures ppm roundtrip and helpers" {
  let red = hsl_color(0.0, 1.0, 0.5)
  assert_eq(red.r, 255)
  assert_eq(red.g, 0)
  assert_eq(red.b, 0)
  let green = hsl_color(120.0, 1.0, 0.5)
  assert_true(green.g > 250)
  let chk = make_checker_image(4, 4, 2, @render.rgb(10, 20, 30), @render.rgb(200, 210, 220))
  assert_eq(chk.get_pixel(0, 0).r, 10)
  assert_eq(chk.get_pixel(2, 0).r, 200)
  assert_eq(chk.get_pixel(2, 2).r, 10)
  let art = make_demo_art(32, 24, 5)
  assert_eq(art.width, 32)
  assert_eq(art.height, 24)
  let img = @render.Image::new(2, 2, @render.rgb(0, 0, 0))
  img.set_pixel(0, 0, @render.rgb(12, 34, 56))
  img.set_pixel(1, 0, @render.rgb(200, 100, 50))
  img.set_pixel(0, 1, @render.rgb(1, 2, 3))
  img.set_pixel(1, 1, @render.rgb(255, 254, 253))
  let ppm = img.to_ppm()
  let back = @render.Image::from_ppm(ppm)
  match back {
    Some(b) => {
      assert_eq(b.width, 2)
      assert_eq(b.height, 2)
      assert_eq(b.get_pixel(0, 0).r, 12)
      assert_eq(b.get_pixel(0, 0).g, 34)
      assert_eq(b.get_pixel(0, 0).b, 56)
      assert_eq(b.get_pixel(1, 1).r, 255)
      assert_eq(b.get_pixel(1, 1).a, 255)
      assert_eq(b.get_pixel(1, 0).b, 50)
    }
    None => assert_true(false)
  }
  let bad = @render.Image::from_ppm(Bytes::make(9, b'x'))
  assert_true(bad is None)
  let cv = @render.Canvas::new(4, 4)
  cv.clear(@render.rgb(7, 8, 9))
  let snap = cv.to_image()
  assert_eq(snap.get_pixel(3, 3).r, 7)
}


test "obj minimal subset parser" {
  let src = "# quad\n" +
    "v 0 0 0\n" +
    "v 2 0 0\n" +
    "v 2 2 0\n" +
    "v 0 2 0\n" +
    "vt 0 0\n" +
    "vt 1 0\n" +
    "vt 1 1\n" +
    "vt 0 1\n" +
    "vn 0 0 1\n" +
    "f 1/1/1 2/2/1 3/3/1 4/4/1\n"
  let m = Mesh::from_obj(src)
  assert_eq(m.vertex_count(), 4)
  assert_eq(m.triangle_count(), 2)
  assert_true(near(m.normals[2], 1.0, 0.001))
  assert_true(near(m.uvs[1], 1.0, 0.001))
  assert_true(near(m.uvs[7], 0.0, 0.001))
  assert_true(near(m.positions[3], 2.0, 0.001))
  assert_true(near(m.positions[7], 2.0, 0.001))
  let src2 = "v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0.5 0.5\n" +
    "vn 0 0 1\n" +
    "f -3//1 -2//1 -1//1\n"
  let m2 = Mesh::from_obj(src2)
  assert_eq(m2.vertex_count(), 3)
  assert_eq(m2.triangle_count(), 1)
  assert_true(near(m2.normals[2], 1.0, 0.001))
  let src3 = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
  let m3 = Mesh::from_obj(src3)
  assert_eq(m3.triangle_count(), 1)
  assert_true(near(m3.normals[2], 1.0, 0.001))
  let empty = Mesh::from_obj("o nothing\n# only comments\n")
  assert_eq(empty.triangle_count(), 0)
}

///|
test "skew/matrix transform helpers" {
  let sk = mat4_skew(45.0, 0.0)
  let p = sk.transform_point(vec3(0.0, 1.0, 0.0))
  assert_true(near(p.x, 1.0, 0.001) && near(p.y, 1.0, 0.001))
  let m = mat4_from_cols_pub([1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 10.0, 20.0, 0.0, 1.0])
  let q = m.transform_point(vec3(1.0, 2.0, 0.0))
  assert_true(near(q.x, 11.0, 0.001) && near(q.y, 22.0, 0.001))
}
