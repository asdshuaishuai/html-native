test "parse draw placement overloads (2/4/6/8)" {
  let p2 = parse_draw_placement("20 30", 360.0, 240.0).unwrap()
  assert_eq(p2.dx, 20.0)
  assert_eq(p2.dw, 360.0)
  assert_eq(p2.has_dest_size, false)
  let p4 = parse_draw_placement("20 30 180 120", 360.0, 240.0).unwrap()
  assert_eq(p4.dw, 180.0)
  assert_eq(p4.has_dest_size, true)
  assert_eq(p4.has_src, false)
  let p8 = parse_draw_placement("10 5 100 50 50 60 200 100", 360.0, 240.0).unwrap()
  assert_eq(p8.sx, 10.0)
  assert_eq(p8.sw, 100.0)
  assert_eq(p8.dx, 50.0)
  assert_eq(p8.dw, 200.0)
  assert_eq(p8.has_src, true)
  assert_true(parse_draw_placement("1 2 0 3", 10.0, 10.0).is_none())
  assert_true(parse_draw_placement("bad 2", 10.0, 10.0).is_none())
  assert_true(parse_draw_placement("1 2 3", 10.0, 10.0).is_none())
}

test "affine inverse and scaled placement hit test" {
  let p = parse_draw_placement("100 40 200 100", 400.0, 200.0).unwrap()
  let m = affine_translate_scale(p.dx, p.dy, p.dw / p.sw, p.dh / p.sh, p.sx, p.sy)
  let box1 = {
    node: 7,
    local_x0: p.sx,
    local_y0: p.sy,
    local_x1: p.sx + p.sw,
    local_y1: p.sy + p.sh,
    transform: m,
  }
  assert_eq(box1.contains_screen(100, 40), true)
  assert_eq(box1.contains_screen(250, 100), true)
  assert_eq(box1.contains_screen(301, 50), false)
  assert_eq(box1.contains_screen(50, 50), false)
  let (lx, ly) = box1.screen_to_local(200, 90).unwrap()
  assert_eq(lx, 200.0)
  assert_eq(ly, 100.0)
}
