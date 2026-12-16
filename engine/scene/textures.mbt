// hn/engine/scene — 程序生成纹理（演示/测试/占位；真实图片由宿主/资源管线转 RGBA 后传入）。
//
// 这些纹理不依赖任何外部图片，用于：样张、单测、`render_tilt_card`/`render_cube` 未提供图片时的
// 兜底占位，以及基准里的固定纹理（避免读文件）。真实图片可通过 `Image::from_ppm` 或宿主解码。

/// HSL → RGB（h 度 0..360，s/l 0..1）。
pub fn hsl_color(h : Float, s : Float, l : Float) -> @render.Color {
  let hh = ((h % 360.0) + 360.0) % 360.0
  let c : Float = ((1.0 : Float) - ((2.0 : Float) * l - 1.0).abs()) * s
  let hp = hh / 60.0
  let x : Float = c * ((1.0 : Float) - (hp % 2.0 - 1.0).abs())
  let mut r : Float = 0.0
  let mut g : Float = 0.0
  let mut b : Float = 0.0
  if hp < 1.0 {
    r = c
    g = x
  } else if hp < 2.0 {
    r = x
    g = c
  } else if hp < 3.0 {
    g = c
    b = x
  } else if hp < 4.0 {
    g = x
    b = c
  } else if hp < 5.0 {
    r = x
    b = c
  } else {
    r = c
    b = x
  }
  let m : Float = l - c * 0.5
  @render.rgba(
    @render.clamp_u8((r + m) * 255.0),
    @render.clamp_u8((g + m) * 255.0),
    @render.clamp_u8((b + m) * 255.0),
    255,
  )
}

/// 两色线性渐变图像（CSS 角度约定）。
pub fn make_gradient_image(
  w : Int,
  h : Int,
  c0 : @render.Color,
  c1 : @render.Color,
  angle_deg : Float,
) -> @render.Image {
  let c = @render.Canvas::new(w, h)
  c.fill_linear_gradient(0, 0, w, h, c0, c1, angle_deg)
  c.to_image()
}

/// 抽象演示纹理：渐变底 + 光斑 + 圆环 + 细网格 + 斜向高光带。
/// 用作占位图/程序化贴图；`seed` 决定色相与构图。
pub fn make_demo_art(w : Int, h : Int, seed : Int) -> @render.Image {
  let ww = if w < 8 { 8 } else { w }
  let hh = if h < 8 { 8 } else { h }
  let c = @render.Canvas::new(ww, hh)
  let wf = Float::from_int(ww)
  let hf = Float::from_int(hh)
  let sf = Float::from_int(seed)
  let hue = (sf * 47.0 + 205.0) % 360.0
  let hue2 = (hue + 48.0) % 360.0
  let d0 = hsl_color(hue, 0.62, 0.16)
  let d1 = hsl_color(hue2, 0.72, 0.46)
  c.fill_linear_gradient(0, 0, ww, hh, d0, d1, 125.0)
  // 大光斑
  let r1 = wf * 0.34
  c.fill_circle(wf * 0.76, hf * 0.3, r1, hsl_color((hue + 28.0) % 360.0, 0.82, 0.66).with_alpha(200))
  c.fill_circle(wf * 0.76, hf * 0.3, r1 * 0.62, hsl_color((hue + 160.0) % 360.0, 0.7, 0.2).with_alpha(210))
  // 细同心环
  let mut k = 0
  while k < 4 {
    let rr = r1 * (0.85 + 0.24 * Float::from_int(k))
    c.stroke_round_rect(
      wf * 0.76 - rr,
      hf * 0.3 - rr,
      rr * 2.0,
      rr * 2.0,
      rr,
      2.0,
      hsl_color((hue + 140.0) % 360.0, 0.85, 0.72).with_alpha(120 - k * 22),
    )
    k += 1
  }
  // 细网格
  let step = (wf / 12.0).max(12.0)
  let mut gx : Float = 0.0
  while gx < wf {
    c.draw_line(gx, 0.0, gx, hf, @render.rgba(255, 255, 255, 18))
    gx += step
  }
  let mut gy : Float = 0.0
  while gy < hf {
    c.draw_line(0.0, gy, wf, gy, @render.rgba(255, 255, 255, 18))
    gy += step
  }
  // 斜向高光带
  c.draw_line(-wf * 0.1, hf * 0.9, wf * 0.55, -hf * 0.1, @render.rgba(255, 255, 255, 28))
  c.draw_line(-wf * 0.05, hf * 1.0, wf * 0.72, -hf * 0.1, @render.rgba(255, 255, 255, 18))
  c.to_image()
}

/// 棋盘格纹理（基准/单测/地板用）。
pub fn make_checker_image(
  w : Int,
  h : Int,
  cell : Int,
  c0 : @render.Color,
  c1 : @render.Color,
) -> @render.Image {
  let ww = if w < 1 { 1 } else { w }
  let hh = if h < 1 { 1 } else { h }
  let cs = if cell < 1 { 1 } else { cell }
  let img = @render.Image::new(ww, hh, c0)
  let mut y = 0
  while y < hh {
    let mut x = 0
    while x < ww {
      let on = ((x / cs) + (y / cs)) % 2 == 0
      img.set_pixel(x, y, if on { c0 } else { c1 })
      x += 1
    }
    y += 1
  }
  img
}
