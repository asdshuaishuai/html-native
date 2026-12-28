// engine/cmd/engine/paint.mbt — DOM + computed style + layout → Canvas 绘制
//
// Phase 0 垂直切片：
//   2D：背景色/线性渐变/圆角、图片（PPM）、位图文本、裁剪；
//   伪 3D：CSS 3D 卡片（perspective 容器 + 子元素 transform → render_tilt_card）、
//          <hn-mesh>（图像网格波浪/光照 → render_image_mesh）、
//          <hn-scene>（<hn-mesh geo="box"> + <hn-light> → render_cube）。
// 未做：通用 3D CSS 逐元素合成（保留到 Phase 3）、box-shadow/filter、文本 shaping/CJK（图片承担）。

fn attr_str(doc : @dom.Document, node : Int, name : String) -> String {
  match doc.get_attr(node, name) {
    Some(v) => v
    None => ""
  }
}

fn attr_int(doc : @dom.Document, node : Int, name : String, fallback : Int) -> Int {
  match doc.get_attr(node, name) {
    Some(v) => {
      let mut i = 0
      while i < v.length() && (v[i].to_int() == 32 || v[i].to_int() == 9) {
        i += 1
      }
      let mut neg = false
      if i < v.length() && v[i].to_int() == 45 {
        neg = true
        i += 1
      }
      let mut n = 0
      let mut any = false
      while i < v.length() {
        let c = v[i].to_int()
        if c >= 48 && c <= 57 {
          n = n * 10 + (c - 48)
          any = true
          i += 1
        } else {
          break
        }
      }
      if !any { fallback } else if neg { -n } else { n }
    }
    None => fallback
  }
}

fn attr_float(doc : @dom.Document, node : Int, name : String, fallback : Double) -> Double {
  match doc.get_attr(node, name) {
    Some(v) => {
      // 取前缀数字
      let n = v.length()
      let mut i = 0
      while i < n && (v[i].to_int() == 32 || v[i].to_int() == 9) {
        i += 1
      }
      let mut neg = false
      if i < n && (v[i].to_int() == 45 || v[i].to_int() == 43) {
        neg = v[i].to_int() == 45
        i += 1
      }
      let mut val = 0.0
      let mut any = false
      while i < n {
        let c = v[i].to_int()
        if c >= 48 && c <= 57 {
          val = val * 10.0 + Double::from_int(c - 48)
          any = true
          i += 1
        } else {
          break
        }
      }
      if i < n && v[i].to_int() == 46 {
        i += 1
        let mut frac = 0.1
        while i < n {
          let c = v[i].to_int()
          if c >= 48 && c <= 57 {
            val += Double::from_int(c - 48) * frac
            frac *= 0.1
            any = true
            i += 1
          } else {
            break
          }
        }
      }
      if !any { fallback } else if neg { -val } else { val }
    }
    None => fallback
  }
}

fn split_float_ws(v : String) -> Array[Double] {
  let out : Array[Double] = []
  let n = v.length()
  let mut i = 0
  while i < n {
    while i < n && (v[i].to_int() == 32 || v[i].to_int() == 9 || v[i].to_int() == 44) {
      i += 1
    }
    let st = i
    while i < n && !(v[i].to_int() == 32 || v[i].to_int() == 9 || v[i].to_int() == 44) {
      i += 1
    }
    if i > st {
      let s = v[st:i].to_owned()
      // 去掉 deg/px 后缀
      let mut e = s.length()
      while e > 0 {
        let c = s[e - 1].to_int()
        if (c >= 48 && c <= 57) || c == 46 || c == 45 {
          break
        }
        e -= 1
      }
      let num = s[0:e].to_owned()
      out.push(attr_float_of_str(num, 0.0))
    }
  }
  out
}

fn attr_float_of_str(s : String, fallback : Double) -> Double {
  let n = s.length()
  let mut i = 0
  while i < n && (s[i].to_int() == 32 || s[i].to_int() == 9) {
    i += 1
  }
  let mut neg = false
  if i < n && (s[i].to_int() == 45 || s[i].to_int() == 43) {
    neg = s[i].to_int() == 45
    i += 1
  }
  let mut val = 0.0
  let mut any = false
  while i < n {
    let c = s[i].to_int()
    if c >= 48 && c <= 57 {
      val = val * 10.0 + Double::from_int(c - 48)
      any = true
      i += 1
    } else {
      break
    }
  }
  if i < n && s[i].to_int() == 46 {
    i += 1
    let mut frac = 0.1
    while i < n {
      let c = s[i].to_int()
      if c >= 48 && c <= 57 {
        val += Double::from_int(c - 48) * frac
        frac *= 0.1
        any = true
        i += 1
      } else {
        break
      }
    }
  }
  if !any { fallback } else if neg { -val } else { val }
}

fn children_all(doc : @dom.Document, node : Int) -> Array[Int] {
  doc.children(node)
}

fn find_first_tag(doc : @dom.Document, node : Int, tag : String) -> Int {
  if doc.is_element(node) && doc.tag(node) == tag {
    return node
  }
  for k in doc.children(node) {
    let r = find_first_tag(doc, k, tag)
    if r >= 0 {
      return r
    }
  }
  -1
}

fn find_first_class(doc : @dom.Document, node : Int, cls : String) -> Int {
  if doc.is_element(node) {
    match doc.get_attr(node, "class") {
      Some(v) => if @dom.has_class_token(v, cls) { return node }
      None => ()
    }
  }
  for k in doc.children(node) {
    let r = find_first_class(doc, k, cls)
    if r >= 0 {
      return r
    }
  }
  -1
}

let gif_anim_cache : Map[String, @render.GifAnim] = Map([])
let gif_clock_ms : Ref[Int64] = { val: 0 }
let gif_speed : Ref[Int] = { val: 1 }

fn gif_frame_at(anim : @render.GifAnim, t_ms : Int64) -> @render.Image {
  if anim.frames.length() <= 1 { return anim.frames[0] }
  let mut total = 0
  for d in anim.delays { total += d }
  if total <= 0 { return anim.frames[0] }
  let mut t = (t_ms % total.to_int64()).to_int()
  if t < 0 { t = 0 }
  let mut acc = 0
  let mut i = 0
  while i < anim.frames.length() {
    acc += anim.delays[i]
    if t < acc { return anim.frames[i] }
    i += 1
  }
  anim.frames[0]
}

fn get_image(
  images : Map[String, @render.Image],
  src : String,
) -> @render.Image? {
  match images.get(src) {
    Some(img) => Some(img)
    None => {
      match load_asset(src) {
        Some(bytes) => {
          let is_png = bytes.length() >= 8 &&
            bytes[0].to_int() == 0x89 &&
            bytes[1].to_int() == 0x50 &&
            bytes[2].to_int() == 0x4E &&
            bytes[3].to_int() == 0x47
          let is_gif = bytes.length() >= 6 && bytes[0].to_int() == 0x47 && bytes[1].to_int() == 0x49 && bytes[2].to_int() == 0x46
          if is_gif {
            let anim = match gif_anim_cache.get(src) {
              Some(a) => a
              None => match @render.gif_anim(bytes) {
                Some(a) => { gif_anim_cache.set(src, a); a }
                None => return None
              }
            }
            return Some(gif_frame_at(anim, gif_clock_ms.val * gif_speed.val.to_int64()))
          }
          let decoded = if is_png {
            @render.Image::from_png(bytes)
          } else {
            @render.Image::from_ppm(bytes)
          }
          match decoded {
            Some(img) => {
              images.set(src, img)
              Some(img)
            }
            None => None
          }
        }
        None => None
      }
    }
  }
}

// 3D 组件渲染缩放（percent，100 = 原生像素；<100 时离屏小画布渲染后双线性上采样）。
// 由 manifest `hn-render-scale` 设置；页面 2D/文字仍原生分辨率。
let render_scale_pct : Ref[Int] = Ref(100)

pub fn set_render_scale(pct : Int) -> Unit {
  render_scale_pct.val = if pct < 25 { 25 } else if pct > 100 { 100 } else { pct }
}

fn render_component(
  canvas : @render.Canvas,
  b : @layout.Box,
  draw : (@render.Canvas, @render.Viewport) -> Unit,
) -> Unit {
  let pct = render_scale_pct.val
  if pct >= 100 {
    draw(canvas, @render.Viewport::new(b.x, b.y, b.w, b.h))
  } else {
    let sw = (b.w * pct / 100).max(1)
    let sh = (b.h * pct / 100).max(1)
    let tmp = @render.Canvas::new(sw, sh)
    draw(tmp, @render.Viewport::new(0, 0, sw, sh))
    canvas.blit_image(tmp.to_image(), b.x, b.y, b.w, b.h, @render.Filter::Bilinear)
  }
}

// M1：静态 3D 组件离屏缓存（hover 时只重渲染被悬停的那张卡；`hn-bench` / 动画组件禁用）。
// 命中缓存 → `blit_image`（alpha 混合）；未命中 → 离屏 Canvas 渲染 → 缓存 → blit。
let component_cache : Map[Int, (String, @render.Image)] = Map([])
const COMPONENT_CACHE_MAX : Int = 16
let cache_hits : Ref[Int] = Ref(0)
let cache_misses : Ref[Int] = Ref(0)
let cache_bypass : Ref[Int] = Ref(0)

fn render_component_cached(
  canvas : @render.Canvas,
  node : Int,
  b : @layout.Box,
  key : String,
  animated : Bool,
  use_cache : Bool,
  draw : (@render.Canvas, @render.Viewport) -> Unit,
) -> Unit {
  if !use_cache || animated {
    if animated { cache_bypass.val = cache_bypass.val + 1 }
    render_component(canvas, b, draw)
    return
  }
  match component_cache.get(node) {
    Some((k, img)) =>
      if k == key {
        cache_hits.val = cache_hits.val + 1
        canvas.blit_image_1to1(img, b.x, b.y)
        return
      }
    None => ()
  }
  cache_misses.val = cache_misses.val + 1
  if component_cache.size() >= COMPONENT_CACHE_MAX {
    component_cache.clear()
  }
  let tmp = @render.Canvas::new(b.w, b.h)
  draw(tmp, @render.Viewport::new(0, 0, b.w, b.h))
  let img = tmp.to_image()
  component_cache.set(node, (key, img))
  canvas.blit_image_1to1(img, b.x, b.y)
}

fn box_key(b : @layout.Box) -> String {
  b.x.to_string() + "," + b.y.to_string() + "," + b.w.to_string() + "," + b.h.to_string()
}

fn has_attr_anim(doc : @dom.Document, node : Int, name : String) -> Bool {
  doc.has_attr(node, name)
}

// 大渐变缓存：同一 (w,h,c0,c1,angle) 只光栅一次，逐帧 1:1 拷贝（静态页面背景的主路径）。
let bg_image_cache : Map[String, @render.Image] = Map([])

fn paint_bg(
  canvas : @render.Canvas,
  cs : @style.ComputedStyle,
  b : @layout.Box,
  vw : Int,
  vh : Int,
) -> Unit {
  match paint_bg_stops(cs) {
    Some((colors, positions, angle)) => {
      // opacity：按 C99/样式层约定 opacity 继承，绘制端只对本元素应用一次
      let op = cs.opacity
      if op < 0.999 {
        let mut i = 0
        while i < colors.length() {
          let c = colors[i]
          colors[i] = @render.rgba(c.r, c.g, c.b, (Float::from_int(c.a) * Float::from_double(op)).to_int())
          i += 1
        }
      }
      let big = b.w * b.h > 60000 && canvas.clip_x0 == 0 && canvas.clip_y0 == 0 && canvas.clip_x1 == canvas.width && canvas.clip_y1 == canvas.height
      let multi = colors.length() > 2
      if big {
        let mut key = b.w.to_string() + "x" + b.h.to_string() + ":" + angle.to_string()
        for i = 0; i < colors.length(); i = i + 1 {
          let c = colors[i]
          key = key + ":" + c.r.to_string() + "," + c.g.to_string() + "," + c.b.to_string() + "," + c.a.to_string() + "@" + positions[i].to_string()
        }
        match bg_image_cache.get(key) {
          Some(img) => canvas.blit_image_copy(img, b.x, b.y)
          None => {
            let tmp = @render.Canvas::new(b.w, b.h)
            if multi {
              tmp.fill_linear_gradient_stops(0, 0, b.w, b.h, colors, positions, angle)
            } else {
              tmp.fill_linear_gradient(0, 0, b.w, b.h, colors[0], colors[1], angle)
            }
            let img = tmp.to_image()
            bg_image_cache.set(key, img)
            canvas.blit_image_copy(img, b.x, b.y)
          }
        }
      } else if multi {
        canvas.fill_linear_gradient_stops(b.x, b.y, b.w, b.h, colors, positions, angle)
      } else {
        canvas.fill_linear_gradient(b.x, b.y, b.w, b.h, colors[0], colors[1], angle)
      }
    }
    None => {
      let c = paint_bg_color(cs)
      let op = cs.opacity
      let cc = if op < 0.999 {
        @render.rgba(c.r, c.g, c.b, (Float::from_int(c.a) * Float::from_double(op)).to_int())
      } else {
        c
      }
      if cc.a > 0 {
        let r = paint_border_radius_box(cs, b.w, b.h)
        if r > 0 {
          canvas.fill_round_rect(
            Float::from_int(b.x),
            Float::from_int(b.y),
            Float::from_int(b.w),
            Float::from_int(b.h),
            Float::from_int(r),
            cc,
          )
        } else {
          canvas.fill_rect(b.x, b.y, b.w, b.h, cc)
        }
      }
    }
  }
}

fn alpha_color(c : @render.Color, op : Double) -> @render.Color {
  if op >= 0.999 {
    c
  } else {
    @render.rgba(c.r, c.g, c.b, (Float::from_int(c.a) * Float::from_double(op)).to_int())
  }
}

// CSS box-shadow（外阴影近似：spread 扩盒 + offset + 柔边；inset/多层依次叠加；不裁剪）。
fn paint_box_shadows(
  canvas : @render.Canvas,
  cs : @style.ComputedStyle,
  b : @layout.Box,
  vw : Int,
  vh : Int,
) -> Unit {
  if cs.box_shadow.length() == 0 {
    return
  }
  let rr = paint_border_radius_box(cs, b.w, b.h)
  for sh in cs.box_shadow {
    if sh.inset {
      continue
    }
    let ox = sh.offset_x.to_int()
    let oy = sh.offset_y.to_int()
    let spread = sh.spread.to_int()
    let blur = sh.blur.to_int()
    let color = alpha_color(paint_color(sh.color), cs.opacity)
    if color.a <= 0 {
      continue
    }
    let sx = b.x + ox - spread
    let sy = b.y + oy - spread
    let sw = b.w + spread * 2
    let shh = b.h + spread * 2
    let r = rr + spread
    if r < 0 || sw <= 0 || shh <= 0 {
      continue
    }
    if blur > 0 {
      canvas.fill_soft_round_rect(
        Float::from_int(sx),
        Float::from_int(sy),
        Float::from_int(sw),
        Float::from_int(shh),
        Float::from_int(r),
        color,
        Float::from_int((blur / 2).max(1)),
      )
    } else {
      canvas.fill_round_rect(
        Float::from_int(sx),
        Float::from_int(sy),
        Float::from_int(sw),
        Float::from_int(shh),
        Float::from_int(r),
        color,
      )
    }
  }
}

// CSS 边框（border-box 内描边；圆角用 stroke_round_rect，直角用四条 fill_rect；四边不同仅近似）。
fn paint_border(
  canvas : @render.Canvas,
  cs : @style.ComputedStyle,
  b : @layout.Box,
  vw : Int,
  vh : Int,
) -> Unit {
  let ctx = lctx(vw, vh)
  let wt = len_px(arr_len(cs.border_width, 0), ctx, 0)
  let wr = len_px(arr_len(cs.border_width, 1), ctx, 0)
  let wb = len_px(arr_len(cs.border_width, 2), ctx, 0)
  let wl = len_px(arr_len(cs.border_width, 3), ctx, 0)
  if wt <= 0 && wr <= 0 && wb <= 0 && wl <= 0 {
    return
  }
  let ct = alpha_color(paint_color(arr_color(cs.border_color, 0)), cs.opacity)
  let cr = alpha_color(paint_color(arr_color(cs.border_color, 1)), cs.opacity)
  let cb = alpha_color(paint_color(arr_color(cs.border_color, 2)), cs.opacity)
  let cl = alpha_color(paint_color(arr_color(cs.border_color, 3)), cs.opacity)
  let r = paint_border_radius_box(cs, b.w, b.h)
  if r > 0 {
    let th = wt.max(wr).max(wb).max(wl)
    let c = if wt > 0 { ct } else if wr > 0 { cr } else if wb > 0 { cb } else { cl }
    if th > 0 && c.a > 0 {
      let rad = (r - th / 2).max(0)
      canvas.stroke_round_rect(
        Float::from_int(b.x + th / 2),
        Float::from_int(b.y + th / 2),
        Float::from_int((b.w - th).max(0)),
        Float::from_int((b.h - th).max(0)),
        Float::from_int(rad),
        Float::from_int(th),
        c,
      )
    }
    return
  }
  if wt > 0 && ct.a > 0 {
    canvas.fill_rect(b.x, b.y, b.w, wt, ct)
  }
  if wb > 0 && cb.a > 0 {
    canvas.fill_rect(b.x, b.y + b.h - wb, b.w, wb, cb)
  }
  let inner_y = b.y + wt
  let inner_h = (b.h - wt - wb).max(0)
  if wl > 0 && cl.a > 0 {
    canvas.fill_rect(b.x, inner_y, wl, inner_h, cl)
  }
  if wr > 0 && cr.a > 0 {
    canvas.fill_rect(b.x + b.w - wr, inner_y, wr, inner_h, cr)
  }
}

fn arr_color(c : Array[@css.Color], i : Int) -> @css.Color {
  if i < c.length() { c[i] } else { @css.Color::rgba(0, 0, 0, 0.0) }
}

fn paint_bg_url(
  canvas : @render.Canvas,
  cs : @style.ComputedStyle,
  b : @layout.Box,
  images : Map[String, @render.Image],
) -> Unit {
  match cs.background_image {
    @css.BackgroundImage::Url(url) => {
      gif_speed.val = 1
      match get_image(images, url) {
        Some(img) => canvas.blit_image_cover(img, b.x, b.y, b.w, b.h, @render.Filter::Bilinear)
        None => ()
      }
    }
    _ => ()
  }
}

fn paint_image_mesh(
  doc : @dom.Document,
  node : Int,
  b : @layout.Box,
  canvas : @render.Canvas,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  use_cache : Bool,
) -> Unit {
  let src = attr_str(doc, node, "src")
  match get_image(images, src) {
    Some(img) => {
      let cols = attr_int(doc, node, "cols", 48)
      let rows = attr_int(doc, node, "rows", 32)
      let amp_px = attr_float(doc, node, "amplitude", 0.0)
      let phase0 = attr_float(doc, node, "phase", 0.0)
      let twist = attr_float(doc, node, "twist", 0.0)
      let rot = split_float_ws(attr_str(doc, node, "rotate"))
      let wire = doc.has_attr(node, "wireframe")
      let unlit = doc.has_attr(node, "unlit")
      let fx = attr_str(doc, node, "effect")
      // 声明式动画：hn-wave-speed (rad/s) 推进波相位；hn-spin (deg/s) 绕 Y 轴旋转。
      let wave_speed = attr_float(doc, node, "hn-wave-speed", 0.0)
      let spin = attr_float(doc, node, "hn-spin", 0.0)
      let t_s = anim_ms.to_double() / 1000.0
      let phase = phase0 + t_s * wave_speed
      let spin_y = t_s * spin
      let animated = has_attr_anim(doc, node, "hn-wave-speed") || has_attr_anim(doc, node, "hn-spin")
      let b_dyn = b
      let key = "mesh|" + box_key(b) + "|" + src + "|" + cols.to_string() + "x" + rows.to_string() + "|" + amp_px.to_string() + "|" + phase.to_string() + "|" + twist.to_string() + "|" + spin_y.to_string() + "|" + wire.to_string() + "|" + unlit.to_string() + "|" + fx
      render_component_cached(canvas, node, b, key, animated, use_cache, fn(c : @render.Canvas, vp : @render.Viewport) {
        let o = @scene.ImageMeshOpts::new(vp)
        o.image = Some(img)
        o.grid_x = cols
        o.grid_y = rows
        o.wave_amp = if amp_px > 0.0 { Float::from_double(amp_px / (b_dyn.w.to_double() * 0.5)) } else { 0.16 }
        o.wave_phase = Float::from_double(phase)
        o.twist = Float::from_double(twist)
        if rot.length() >= 1 { o.rotate_x = Float::from_double(rot[0]) }
        if rot.length() >= 2 { o.rotate_y = Float::from_double(rot[1] + spin_y) }
        if rot.length() >= 3 { o.rotate_z = Float::from_double(rot[2]) }
        o.wireframe = wire
        o.lit = !unlit
        if fx == "twist" || fx == "saddle" { o.twist = 0.45 }
        let _ = @scene.render_image_mesh(c, o)
      })
    }
    None => {
      // 缺图：画一个占位背景
      canvas.fill_rect(b.x, b.y, b.w, b.h, @render.hex(0x1A2138))
    }
  }
}

fn child_mesh_node(doc : @dom.Document, node : Int) -> Int {
  for k in doc.children(node) {
    if doc.is_element(k) && doc.tag(k) == "hn-mesh" {
      return k
    }
  }
  -1
}

fn scene_draw_geo(
  canvas : @render.Canvas,
  node : Int,
  b : @layout.Box,
  mesh : @scene.Mesh,
  mcol : @render.Color,
  bg : @render.Color,
  rot : Array[Double],
  spin : Double,
  spin_x : Double,
  wire : Bool,
  eye : Array[Double],
  target : Array[Double],
  fov : Double,
  lights : Array[(Double, Double, Double, Double)],
  ambient : Double?,
  use_cache : Bool,
  key_prefix : String,
  anim_ms : Int64,
) -> Unit {
  let spin_t = anim_ms.to_double() / 1000.0
  let ry = (if rot.length() >= 2 { rot[1] } else { 0.0 }) + spin_t * spin
  let rx = (if rot.length() >= 1 { rot[0] } else { 0.0 }) + spin_t * spin_x
  let rz = if rot.length() >= 3 { rot[2] } else { 0.0 }
  let model = @scene.mat4_mul(
    @scene.mat4_rotate_y(Float::from_double(ry)),
    @scene.mat4_mul(@scene.mat4_rotate_x(Float::from_double(rx)), @scene.mat4_rotate_z(Float::from_double(rz))),
  )
  let ex = if eye.length() >= 3 { eye[0] } else { 0.0 }
  let ey = if eye.length() >= 3 { eye[1] } else { 1.2 }
  let ez = if eye.length() >= 3 { eye[2] } else { 3.2 }
  let tx = if target.length() >= 3 { target[0] } else { 0.0 }
  let ty = if target.length() >= 3 { target[1] } else { 0.0 }
  let tz = if target.length() >= 3 { target[2] } else { 0.0 }
  let animated2 = key_prefix.contains("anim=1")
  let key = "geo|" + key_prefix + "|" + box_key(b) + "|" + rot_key_str(rot) + "|" + (spin_t * spin).to_string() + "|" + (spin_t * spin_x).to_string() + "|" + wire.to_string() + "|" + mcol.r.to_string() + "," + mcol.g.to_string() + "," + mcol.b.to_string() + "," + mcol.a.to_string() + "|" + bg.r.to_string() + "," + bg.g.to_string() + "," + bg.b.to_string() + "," + bg.a.to_string()
  render_component_cached(canvas, node, b, key, animated2, use_cache, fn(c : @render.Canvas, vp : @render.Viewport) {
    let cam = @scene.Camera::perspective(
      @scene.vec3(Float::from_double(ex), Float::from_double(ey), Float::from_double(ez)),
      @scene.vec3(Float::from_double(tx), Float::from_double(ty), Float::from_double(tz)),
      @scene.vec3(0.0, 1.0, 0.0),
      Float::from_double(fov),
      0.1,
      100.0,
    )
    let scene = @scene.Scene::new(cam)
    scene.background = bg
    scene.wireframe = wire
    if lights.length() > 0 {
      scene.clear_lights()
      let a = match ambient { Some(v) => v; None => 0.25 }
      scene.set_ambient(Float::from_double(a), Float::from_double(a), Float::from_double(a))
      for l in lights {
        scene.add_dir_light(Float::from_double(l.0), Float::from_double(l.1), Float::from_double(l.2), Float::from_double(l.3), Float::from_double(l.3), Float::from_double(l.3))
      }
    } else {
      match ambient {
        Some(a) => scene.set_ambient(Float::from_double(a), Float::from_double(a), Float::from_double(a))
        None => ()
      }
    }
    let mat = @render.Material::new(mcol)
    let _ = scene.add_node(mesh, mat, model)
    let _ = @scene.render_scene(c, scene, vp)
  })
}

fn rot_key_str(rot : Array[Double]) -> String {
  (if rot.length() >= 1 { rot[0].to_string() } else { "0" }) + "," + (if rot.length() >= 2 { rot[1].to_string() } else { "0" }) + "," + (if rot.length() >= 3 { rot[2].to_string() } else { "0" })
}

fn has_attr_anim_key(k : String) -> Bool {
  k.contains("anim=1")
}

fn paint_scene(
  doc : @dom.Document,
  node : Int,
  b : @layout.Box,
  cs : @style.ComputedStyle,
  style_map : @style.ComputedStyles,
  canvas : @render.Canvas,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  use_cache : Bool,
) -> Unit {
  if has_multiple_or_tex_meshes(doc, node) {
    paint_scene_multi(doc, node, b, cs, style_map, canvas, images, anim_ms)
    return
  }
  // 背景色：hn-scene 的 background attr 或 CSS background-color
  let bg_attr = attr_str(doc, node, "background")
  let bg = if bg_attr != "" {
    match @css.parse_color_from_string(bg_attr) {
      Some(c) => paint_color(c)
      None => @render.hex(0x0B1024)
    }
  } else {
    let c = paint_bg_color(cs)
    if c.a > 0 { c } else { @render.hex(0x0B1024) }
  }
  // 子 hn-mesh / hn-light
  let mut src = attr_str(doc, node, "src")
  let mut rot = split_float_ws(attr_str(doc, node, "rotate"))
  let mut wire = false
  let mut light_intensity = 1.0
  let mut ambient = 0.38
  let mut geo = attr_str(doc, node, "geo")
  let mut mesh_color = attr_str(doc, node, "color")
  let mut cam_eye = split_float_ws(attr_str(doc, node, "camera"))
  let mut cam_target = split_float_ws(attr_str(doc, node, "target"))
  let mut fov = attr_float(doc, node, "fov", 45.0)
  let lights : Array[(Double, Double, Double, Double)] = []
  let mut ambient_opt : Double? = None
  for k in doc.children(node) {
    if doc.is_element(k) {
      let tag = doc.tag(k)
      if tag == "hn-mesh" {
        let s = attr_str(doc, k, "src")
        if s != "" { src = s }
        let r = split_float_ws(attr_str(doc, k, "rotate"))
        if r.length() > 0 { rot = r }
        if doc.has_attr(k, "wireframe") { wire = true }
        let g = attr_str(doc, k, "geo")
        if g != "" { geo = g }
        let mc = attr_str(doc, k, "color")
        if mc != "" { mesh_color = mc }
      } else if tag == "hn-light" {
        let ty = attr_str(doc, k, "type")
        let inten = attr_float(doc, k, "intensity", 1.0)
        if ty == "ambient" {
          ambient = inten
          ambient_opt = Some(inten)
        } else {
          light_intensity = inten
          let d = split_float_ws(attr_str(doc, k, "dir"))
          if d.length() >= 3 {
            lights.push((d[0], d[1], d[2], inten))
          }
        }
      } else if tag == "hn-camera" {
        let p = split_float_ws(attr_str(doc, k, "pos"))
        if p.length() >= 3 { cam_eye = p }
        let t = split_float_ws(attr_str(doc, k, "target"))
        if t.length() >= 3 { cam_target = t }
        let f = attr_float(doc, k, "fov", 0.0)
        if f > 0.0 { fov = f }
      }
    }
  }
  let _ = light_intensity
  let _ = ambient
  // 声明式动画：hn-spin (deg/s) 绕 Y 轴旋转；hn-spin-x 绕 X。
  let spin = attr_float(doc, node, "hn-spin", 0.0)
  let spin_x = attr_float(doc, node, "hn-spin-x", 0.0)
  let t_s = anim_ms.to_double() / 1000.0
  let spin_y = t_s * spin
  let spin_xv = t_s * spin_x
  let animated = has_attr_anim(doc, node, "hn-spin") || has_attr_anim(doc, node, "hn-spin-x")
  // M4：内置几何（geo=sphere|cylinder|plane|box）+ 相机/灯光属性 → 通用场景渲染。
  if geo != "" && geo != "box" && !(src.length() > 4 && src[src.length() - 4:].to_owned().to_lower() == ".obj") {
    let mesh = match geo {
      "sphere" => @scene.Mesh::sphere(1.0, 28, 18)
      "cylinder" => @scene.Mesh::cylinder(0.8, 2.0, 28)
      "plane" => @scene.Mesh::plane(2.4, 2.4, 1, 1)
      _ => @scene.Mesh::box(2.0, 2.0, 2.0)
    }
    let mut mcol = @render.rgba(127, 208, 192, 255)
    match @css.parse_color_from_string(mesh_color) {
      Some(c) => mcol = paint_color(c)
      None => ()
    }
    let animated_tag = if has_attr_anim(doc, node, "hn-spin") || has_attr_anim(doc, node, "hn-spin-x") { "anim=1" } else { "anim=0" }
    scene_draw_geo(canvas, node, b, mesh, mcol, bg, rot, spin, spin_x, wire, cam_eye, cam_target, fov, lights, ambient_opt, use_cache, geo + "|" + animated_tag, anim_ms)
    return
  }
  // M4：<hn-scene> + <hn-mesh src="*.obj"> → 通用场景渲染（OBJ 解析/自动居中缩放/光照/深度/线框）。
  if src.length() > 4 && src[src.length() - 4:].to_owned().to_lower() == ".obj" {
    match load_asset(src) {
      Some(obytes) => {
        let mesh = @scene.Mesh::from_obj(@utf8.decode_lossy(obytes))
        if mesh.triangle_count() > 0 {
          // 依据包围盒自动居中并缩放到 ~[-1,1]（模型可任意尺寸）
          let mut minx : Float = 1.0e9
          let mut miny : Float = 1.0e9
          let mut minz : Float = 1.0e9
          let mut maxx : Float = -1.0e9
          let mut maxy : Float = -1.0e9
          let mut maxz : Float = -1.0e9
          let mut i = 0
          while i * 3 + 2 < mesh.positions.length() {
            let px = mesh.positions[i * 3]
            let py = mesh.positions[i * 3 + 1]
            let pz = mesh.positions[i * 3 + 2]
            if px < minx { minx = px }
            if py < miny { miny = py }
            if pz < minz { minz = pz }
            if px > maxx { maxx = px }
            if py > maxy { maxy = py }
            if pz > maxz { maxz = pz }
            i += 1
          }
          let cx : Float = (minx + maxx) * (0.5 : Float)
          let cy : Float = (miny + maxy) * (0.5 : Float)
          let cz : Float = (minz + maxz) * (0.5 : Float)
          let ext : Float = (maxx - minx).max((maxy - miny).max(maxz - minz)).max((0.0001 : Float))
          let sc : Float = (2.0 : Float) / ext
          let base = @scene.mat4_mul(
            @scene.mat4_scale(sc, sc, sc),
            @scene.mat4_translate(-cx, -cy, -cz),
          )
          let spin_t = anim_ms.to_double() / 1000.0
          let ry = (if rot.length() >= 2 { rot[1] } else { 0.0 }) + spin_t * spin
          let rx = (if rot.length() >= 1 { rot[0] } else { 0.0 }) + spin_t * spin_x
          let rz = if rot.length() >= 3 { rot[2] } else { 0.0 }
          let model = @scene.mat4_mul(
            @scene.mat4_rotate_y(Float::from_double(ry)),
            @scene.mat4_mul(@scene.mat4_rotate_x(Float::from_double(rx)), @scene.mat4_mul(@scene.mat4_rotate_z(Float::from_double(rz)), base)),
          )
          let mut col_attr = attr_str(doc, node, "color")
          if col_attr == "" {
            let c2 = attr_str(doc, child_mesh_node(doc, node), "color")
            if c2 != "" { col_attr = c2 }
          }
          let mut mcol = @render.rgba(127, 208, 192, 255)
          match @css.parse_color_from_string(col_attr) {
            Some(c) => mcol = paint_color(c)
            None => ()
          }
          let mat = @render.Material::new(mcol)
          let animated = has_attr_anim(doc, node, "hn-spin") || has_attr_anim(doc, node, "hn-spin-x")
          let rot_key2 = (if rot.length() >= 1 { rot[0].to_string() } else { "0" }) + "," + (if rot.length() >= 2 { rot[1].to_string() } else { "0" }) + "," + (if rot.length() >= 3 { rot[2].to_string() } else { "0" })
          let key = "obj|" + box_key(b) + "|" + src + "|" + rot_key2 + "|" + (spin_t * spin).to_string() + "|" + (spin_t * spin_x).to_string() + "|" + wire.to_string() + "|" + mcol.r.to_string() + "," + mcol.g.to_string() + "," + mcol.b.to_string() + "," + mcol.a.to_string() + "|" + bg.r.to_string() + "," + bg.g.to_string() + "," + bg.b.to_string() + "," + bg.a.to_string()
          render_component_cached(canvas, node, b, key, animated, use_cache, fn(c : @render.Canvas, vp : @render.Viewport) {
            let ex = if cam_eye.length() >= 3 { cam_eye[0] } else { 0.0 }
            let ey = if cam_eye.length() >= 3 { cam_eye[1] } else { 1.2 }
            let ez = if cam_eye.length() >= 3 { cam_eye[2] } else { 3.2 }
            let tx = if cam_target.length() >= 3 { cam_target[0] } else { 0.0 }
            let ty = if cam_target.length() >= 3 { cam_target[1] } else { 0.0 }
            let tz = if cam_target.length() >= 3 { cam_target[2] } else { 0.0 }
            let cam = @scene.Camera::perspective(
              @scene.vec3(Float::from_double(ex), Float::from_double(ey), Float::from_double(ez)),
              @scene.vec3(Float::from_double(tx), Float::from_double(ty), Float::from_double(tz)),
              @scene.vec3(0.0, 1.0, 0.0),
              Float::from_double(fov),
              0.1,
              100.0,
            )
            let scene = @scene.Scene::new(cam)
            scene.background = bg
            scene.wireframe = wire
            if lights.length() > 0 {
              scene.clear_lights()
              let a = match ambient_opt { Some(v) => v; None => 0.25 }
              scene.set_ambient(Float::from_double(a), Float::from_double(a), Float::from_double(a))
              for l in lights {
                scene.add_dir_light(Float::from_double(l.0), Float::from_double(l.1), Float::from_double(l.2), Float::from_double(l.3), Float::from_double(l.3), Float::from_double(l.3))
              }
            } else {
              match ambient_opt {
                Some(a) => scene.set_ambient(Float::from_double(a), Float::from_double(a), Float::from_double(a))
                None => ()
              }
            }
            let _ = scene.add_node(mesh, mat, model)
            let _ = @scene.render_scene(c, scene, vp)
          })
          return
        }
      }
      None => ()
    }
  }
  let mut face_img : @render.Image? = None
  if src != "" {
    face_img = get_image(images, src)
  }
  let rot_key = (if rot.length() >= 1 { rot[0].to_string() } else { "0" }) + "," + (if rot.length() >= 2 { rot[1].to_string() } else { "0" }) + "," + (if rot.length() >= 3 { rot[2].to_string() } else { "0" })
  let key = "cube|" + box_key(b) + "|" + src + "|" + rot_key + "|" + spin_y.to_string() + "|" + spin_xv.to_string() + "|" + wire.to_string() + "|" + bg.r.to_string() + "," + bg.g.to_string() + "," + bg.b.to_string() + "," + bg.a.to_string()
  render_component_cached(canvas, node, b, key, animated, use_cache, fn(c : @render.Canvas, vp : @render.Viewport) {
    let o2 = @scene.CubeOpts::new(vp)
    o2.background = bg
    if rot.length() >= 1 { o2.rotate_x = Float::from_double(rot[0] + spin_xv) }
    if rot.length() >= 2 { o2.rotate_y = Float::from_double(rot[1] + spin_y) }
    if rot.length() >= 3 { o2.rotate_z = Float::from_double(rot[2]) }
    o2.wireframe = wire
    match face_img {
      Some(img) => {
        let faces : Array[@render.Image] = []
        for _i = 0; _i < 6; _i = _i + 1 {
          faces.push(img)
        }
        o2.faces = faces
      }
      None => ()
    }
    let _ = @scene.render_cube(c, o2)
  })
}

// ---------------------------------------------------------------------------
// 主绘制
// ---------------------------------------------------------------------------

fn is_descendant_of(doc : @dom.Document, node : Int, ancestor : Int) -> Bool {
  let mut p = doc.parent(node)
  while p >= 0 {
    if p == ancestor {
      return true
    }
    p = doc.parent(p)
  }
  false
}

fn first_run_baseline(layout : @layout.Layout, doc : @dom.Document, li : Int) -> Int {
  for r in layout.text_runs {
    if is_descendant_of(doc, r.node, li) {
      return r.baseline
    }
  }
  -1
}

// <ol>/<ul> 的 <li> 标记（::marker 未解析；用 li 的颜色/字号，画在 li 盒左侧标号区）。
fn paint_list_marker(
  doc : @dom.Document,
  node : Int,
  b : @layout.Box,
  cs : @style.ComputedStyle,
  layout : @layout.Layout,
  canvas : @render.Canvas,
  vw : Int,
  vh : Int,
) -> Unit {
  let parent = doc.parent(node)
  if parent < 0 || !doc.is_element(parent) {
    return
  }
  let ptag = doc.tag(parent)
  let ordered = ptag == "ol"
  if ptag != "ol" && ptag != "ul" && ptag != "menu" {
    return
  }
  let mut idx = 0
  for k in doc.element_children(parent) {
    if k == node {
      break
    }
    if doc.tag(k) == "li" {
      idx += 1
    }
  }
  let marker = if ordered { (idx + 1).to_string() + "." } else { "•" }
  let st = to_layout_style(cs, vw, vh)
  let m = measure_text_styled(marker, st)
  let mx = b.x - m.width - 10
  let mut baseline = first_run_baseline(layout, doc, node)
  if baseline < 0 {
    let fs = cs.font_size.to_int().max(1)
    let lh = (fs * 145 / 100).max(fs).max(m.height)
    baseline = b.y + (lh - (m.ascent + m.descent)) / 2 + m.ascent
  }
  draw_text_run(canvas, marker, mx, baseline, cs)
}

let transform_guard : Ref[Int] = { val: -1 }
let skip_body_bg : Ref[Bool] = { val: false }
let glass_bg_mode : Ref[Bool] = { val: false }
let paint_ops : Ref[Int] = { val: 0 }

fn tf_len(l : @css.Length, vw : Int, vh : Int) -> Float {
  Float::from_double(len_px(l, lctx(vw, vh), 0).to_double())
}

fn transform_matrix_of(cs : @style.ComputedStyle, vw : Int, vh : Int) -> (@scene.Mat4, Float) {
  let mut m = @scene.mat4_identity()
  let mut persp : Float = 0.0
  // 独立 transform 属性（C99 顺序）：translate → rotate(z/x/y) → scale → transform 列表。
  if cs.translate_x != 0.0 || cs.translate_y != 0.0 || cs.translate_z != 0.0 {
    m = @scene.mat4_mul(m, @scene.mat4_translate(Float::from_double(cs.translate_x), Float::from_double(cs.translate_y), Float::from_double(cs.translate_z)))
  }
  if cs.rotate != 0.0 {
    m = @scene.mat4_mul(m, @scene.mat4_rotate_z(Float::from_double(cs.rotate)))
  }
  if cs.rotate_x != 0.0 {
    m = @scene.mat4_mul(m, @scene.mat4_rotate_x(Float::from_double(cs.rotate_x)))
  }
  if cs.rotate_y != 0.0 {
    m = @scene.mat4_mul(m, @scene.mat4_rotate_y(Float::from_double(cs.rotate_y)))
  }
  if cs.scale != 1.0 || cs.scale_x != 1.0 || cs.scale_y != 1.0 {
    m = @scene.mat4_mul(m, @scene.mat4_scale(Float::from_double(cs.scale * cs.scale_x), Float::from_double(cs.scale * cs.scale_y), 1.0))
  }
  if cs.skew_x != 0.0 || cs.skew_y != 0.0 {
    m = @scene.mat4_mul(m, @scene.mat4_skew(Float::from_double(cs.skew_x), Float::from_double(cs.skew_y)))
  }
  for tf in cs.transform {
    let f = match tf {
      @css.TransformFunc::Translate(x, y) => @scene.mat4_translate(tf_len(x, vw, vh), tf_len(y, vw, vh), 0.0)
      @css.TransformFunc::TranslateX(x) => @scene.mat4_translate(tf_len(x, vw, vh), 0.0, 0.0)
      @css.TransformFunc::TranslateY(y) => @scene.mat4_translate(0.0, tf_len(y, vw, vh), 0.0)
      @css.TransformFunc::TranslateZ(z) => @scene.mat4_translate(0.0, 0.0, tf_len(z, vw, vh))
      @css.TransformFunc::Translate3d(x, y, z) => @scene.mat4_translate(tf_len(x, vw, vh), tf_len(y, vw, vh), tf_len(z, vw, vh))
      @css.TransformFunc::Scale(x, y) => @scene.mat4_scale(Float::from_double(x), Float::from_double(y), 1.0)
      @css.TransformFunc::ScaleX(x) => @scene.mat4_scale(Float::from_double(x), 1.0, 1.0)
      @css.TransformFunc::ScaleY(y) => @scene.mat4_scale(1.0, Float::from_double(y), 1.0)
      @css.TransformFunc::ScaleZ(z) => @scene.mat4_scale(1.0, 1.0, Float::from_double(z))
      @css.TransformFunc::Scale3d(x, y, z) => @scene.mat4_scale(Float::from_double(x), Float::from_double(y), Float::from_double(z))
      @css.TransformFunc::Rotate(a) => @scene.mat4_rotate_z(Float::from_double(a))
      @css.TransformFunc::RotateX(a) => @scene.mat4_rotate_x(Float::from_double(a))
      @css.TransformFunc::RotateY(a) => @scene.mat4_rotate_y(Float::from_double(a))
      @css.TransformFunc::RotateZ(a) => @scene.mat4_rotate_z(Float::from_double(a))
      @css.TransformFunc::Skew(x, y) => @scene.mat4_skew(Float::from_double(x), Float::from_double(y))
      @css.TransformFunc::SkewX(x) => @scene.mat4_skew(Float::from_double(x), 0.0)
      @css.TransformFunc::SkewY(y) => @scene.mat4_skew(0.0, Float::from_double(y))
      @css.TransformFunc::Rotate3d(x, y, z, a) => @scene.mat4_rotate_axis(@scene.vec3(Float::from_double(x), Float::from_double(y), Float::from_double(z)), Float::from_double(a))
      @css.TransformFunc::Matrix(v) => {
        if v.length() >= 6 {
          @scene.mat4_from_cols_pub([v[0], v[1], 0.0, 0.0, v[2], v[3], 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, v[4], v[5], 0.0, 1.0])
        } else {
          @scene.mat4_identity()
        }
      }
      @css.TransformFunc::Matrix3d(v) => {
        if v.length() >= 16 { @scene.mat4_from_cols_pub(v) } else { @scene.mat4_identity() }
      }
      @css.TransformFunc::Perspective(d) => {
        let v = tf_len(d, vw, vh)
        if v > 0.0 { persp = v }
        @scene.mat4_identity()
      }
      _ => @scene.mat4_identity()
    }
    m = @scene.mat4_mul(m, f)
  }
  (m, persp)
}

fn transform_origin_px(cs : @style.ComputedStyle, w : Int, h : Int, vw : Int, vh : Int) -> (Float, Float) {
  let ctx = @css.LengthContext::new(14.0, 16.0, w.to_double(), h.to_double())
  let ox = cs.transform_origin.x.to_px(ctx)
  let oy = cs.transform_origin.y.to_px(ctx)
  let _ = vw
  let _ = vh
  (Float::from_double(ox), Float::from_double(oy))
}

fn transform_origin_z_px(cs : @style.ComputedStyle, w : Int, h : Int) -> Float {
  let ctx = @css.LengthContext::new(14.0, 16.0, w.to_double(), h.to_double())
  Float::from_double(cs.transform_origin.z.to_px(ctx))
}

fn shift_layout_subtree(
  doc : @dom.Document,
  layout : @layout.Layout,
  node : Int,
  dx : Int,
  dy : Int,
) -> (@layout.Layout, Map[Int, Array[@layout.TextRun]], Map[Int, Array[@layout.InlineBox]]) {
  let ids : Array[Int] = []
  let stack : Array[Int] = [node]
  while stack.length() > 0 {
    let k = stack.pop().unwrap()
    ids.push(k)
    for ch in doc.children(k) {
      stack.push(ch)
    }
  }
  let boxes : Map[Int, @layout.Box] = Map([])
  for id in ids {
    match layout.boxes.get(id) {
      Some(b) => boxes.set(id, { ..b, x: b.x - dx, y: b.y - dy })
      None => ()
    }
  }
  let runs : Array[@layout.TextRun] = []
  for r in layout.text_runs {
    if ids.contains(r.node) {
      runs.push({ ..r, x: r.x - dx, y: r.y - dy, baseline: r.baseline - dy })
    }
  }
  let runs_by_node : Map[Int, Array[@layout.TextRun]] = Map([])
  for r in runs {
    match runs_by_node.get(r.node) {
      Some(arr) => arr.push(r)
      None => runs_by_node.set(r.node, [r])
    }
  }
  let iboxes : Array[@layout.InlineBox] = []
  for ib in layout.inline_boxes {
    if ids.contains(ib.node) {
      iboxes.push({ ..ib, x: ib.x - dx, y: ib.y - dy })
    }
  }
  let iboxes_by_node : Map[Int, Array[@layout.InlineBox]] = Map([])
  for ib in iboxes {
    match iboxes_by_node.get(ib.node) {
      Some(arr) => arr.push(ib)
      None => iboxes_by_node.set(ib.node, [ib])
    }
  }
  let sl : @layout.Layout = {
    boxes,
    text_runs: runs,
    inline_boxes: iboxes,
    viewport_w: layout.viewport_w,
    viewport_h: layout.viewport_h,
  }
  (sl, runs_by_node, iboxes_by_node)
}

fn paint_child_order(
  doc : @dom.Document,
  node : Int,
  cs : @style.ComputedStyle,
  style_map : @style.ComputedStyles,
  layout : @layout.Layout,
  vw : Int,
  vh : Int,
) -> Array[Int] {
  let kids = doc.children(node)
  if cs.transform_style.to_string() != "preserve-3d" {
    return kids
  }
  // 深度排序：按子元素变换后中心 depth 升序（远→近）；无 transform 的深度 0。
  let depths : Array[Float] = []
  for k in kids {
    let mut d : Float = 0.0
    if doc.is_element(k) {
      match style_map.get(k) {
        Some(ccs) =>
          if ccs.transform.length() > 0 {
            match layout.boxes.get(k) {
              Some(cb) =>
                if cb.w > 0 && cb.h > 0 {
                  let (tf, own_persp) = transform_matrix_of(ccs, vw, vh)
                  let mut persp = own_persp
                  if persp <= 0.0 && cs.perspective > 0.5 {
                    persp = Float::from_double(cs.perspective)
                  }
                  let (ox, oy) = transform_origin_px(ccs, cb.w, cb.h, vw, vh)
                  let oz = transform_origin_z_px(ccs, cb.w, cb.h)
                  let m = @scene.css_layer_matrix_z(
                    Float::from_int(cb.x),
                    Float::from_int(cb.y),
                    Float::from_int(cb.w),
                    Float::from_int(cb.h),
                    tf,
                    persp,
                    Float::from_int(cb.x + cb.w / 2),
                    Float::from_int(cb.y + cb.h / 2),
                    ox,
                    oy,
                    oz,
                  )
                  d = @scene.css_depth(m, Float::from_int(cb.w / 2), Float::from_int(cb.h / 2))
                }
              None => ()
            }
          }
        None => ()
      }
    }
    depths.push(d)
  }
  // 稳定插入排序
  let order : Array[Int] = []
  let ds : Array[Float] = []
  for i = 0; i < kids.length(); i = i + 1 {
    let k = kids[i]
    let d = depths[i]
    let mut pos = order.length()
    while pos > 0 && ds[pos - 1] > d {
      pos -= 1
    }
    order.insert(pos, k)
    ds.insert(pos, d)
  }
  order
}

let paint_skip_tex_sources : Ref[Bool] = { val: true }

fn paint_node(
  doc : @dom.Document,
  node : Int,
  parent_cs : @style.ComputedStyle?,
  style_map : @style.ComputedStyles,
  layout : @layout.Layout,
  canvas : @render.Canvas,
  vw : Int,
  vh : Int,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  use_cache : Bool,
  runs_by_node : Map[Int, Array[@layout.TextRun]],
  inline_boxes_by_node : Map[Int, Array[@layout.InlineBox]],
) -> Unit {
  if doc.is_text(node) {
    let pcs = match parent_cs { Some(cs) => cs; None => return }
    match runs_by_node.get(node) {
      Some(runs) => {
        for r in runs {
          // 视口裁剪：完全在 clip 外的 run 不做 shape 查找/逐 glyph 合成（大列表/滚动场景关键）。
          if r.x >= canvas.clip_x1 || r.x + r.width <= canvas.clip_x0 ||
              r.baseline - r.height >= canvas.clip_y1 || r.baseline <= canvas.clip_y0 {
            continue
          }
          paint_ops.val += 1
          let pnode = doc.parent(node)
          let mut drawn_ellipsis = false
          if pcs.text_overflow.to_string() == "ellipsis" && pnode >= 0 {
            match layout.boxes.get(pnode) {
              Some(pb) => {
                let pls = to_layout_style(pcs, pb.w.max(1), pb.h.max(1))
                let avail_w = pb.w - pls.padding_left - pls.padding_right
                let rem_w = avail_w - (r.x - (pb.x + pls.padding_left))
                if r.width > rem_w && rem_w > 0 {
                  let ell_w = measure_text_styled("…", to_layout_style(pcs, pb.w.max(1), pb.h.max(1))).width
                  let sv_m = to_layout_style(pcs, pb.w.max(1), pb.h.max(1))
                  let mut lo = 0
                  let mut hi = @text.text_char_count(r.text)
                  if ell_w < rem_w {
                    while lo < hi {
                      let mid = (lo + hi + 1) / 2
                      let mw = measure_text_styled(@text.text_prefix_chars(r.text, mid), sv_m).width + ell_w
                      if mw <= rem_w { lo = mid } else { hi = mid - 1 }
                    }
                  }
                  let short_txt = @text.text_prefix_chars(r.text, lo) + "…"
                  draw_text_run(canvas, short_txt, r.x, r.baseline, pcs)
                  drawn_ellipsis = true
                }
              }
              None => ()
            }
          }
          if !drawn_ellipsis {
            draw_text_run(canvas, r.text, r.x, r.baseline, pcs)
          }
        }
        return
      }
      None => ()
    }
    let b = match layout.boxes.get(node) { Some(b) => b; None => return }
    let txt = doc.text_content(node)
    let mut blank = true
    for ch in txt {
      let c = ch.to_int()
      if !(c == 32 || c == 9 || c == 10 || c == 13) { blank = false; break }
    }
    if blank { return }
    let s = font_scale(pcs.font_size.to_int())
    let col = alpha_color(paint_color(pcs.color), pcs.opacity)
    draw_text(canvas, b.x, b.y, txt, col, s)
    return
  }
  if !doc.is_element(node) {
    return
  }
  let tag = doc.tag(node)
  if paint_skip_tex_sources.val && is_tex_source_ref(doc, node) {
    return
  }
  if tag == "meter" {
    match layout.boxes.get(node) {
      Some(mb) => {
        if mb.w > 0 && mb.h > 0 {
          let mn = parse_float_simple(attr_str(doc, node, "min"))
          let mx0 = parse_float_simple(attr_str(doc, node, "max"))
          let mx = if mx0 > mn { mx0 } else { mn + 1.0 }
          let span = mx - mn
          let low = if attr_str(doc, node, "low") != "" { parse_float_simple(attr_str(doc, node, "low")) } else { mn + span * 0.33 }
          let high = if attr_str(doc, node, "high") != "" { parse_float_simple(attr_str(doc, node, "high")) } else { mn + span * 0.67 }
          let optimum = if attr_str(doc, node, "optimum") != "" { parse_float_simple(attr_str(doc, node, "optimum")) } else { mn + span * 0.5 }
          let value = if attr_str(doc, node, "value") != "" { parse_float_simple(attr_str(doc, node, "value")) } else { 0.0 }
          // HTML meter band coloring: optimal zone green, suboptimal yellow, worst red.
          let zone = fn(v : Float) -> Int {
            if v < low { if optimum < low { 0 } else if optimum > high { 2 } else { 1 } }
            else if v > high { if optimum > high { 0 } else if optimum < low { 2 } else { 1 } }
            else { if optimum >= low && optimum <= high { 0 } else { 1 } }
          }
          let z = zone(value)
          let col = if z == 0 { @render.rgba(46, 204, 113, 255) } else if z == 1 { @render.rgba(241, 196, 15, 255) } else { @render.rgba(231, 76, 60, 255) }
          let mut frac = (value - mn) / span
          if frac < 0.0 { frac = 0.0 }
          if frac > 1.0 { frac = 1.0 }
          let fx = Float::from_int(mb.x)
          let fy = Float::from_int(mb.y)
          let fw = Float::from_int(mb.w)
          let fh = Float::from_int(mb.h)
          let rad = Float::from_int((mb.h / 3).min(6))
          canvas.fill_round_rect(fx, fy, fw, fh, rad, @render.rgba(40, 48, 66, 255))
          let fw_fill = fw * frac
          if fw_fill > 1.0 {
            canvas.fill_round_rect(fx, fy, fw_fill, fh, rad, col)
          }
        }
      }
      None => ()
    }
    return
  }
  if tag == "progress" {
    let pb_opt = layout.boxes.get(node)
    match pb_opt {
      Some(pb) => {
        if pb.w > 0 && pb.h > 0 {
          let mx_s = attr_str(doc, node, "max")
          let vl_s = attr_str(doc, node, "value")
          let mut mx : Float = 1.0
          let mut vl : Float = 0.0
          if mx_s != "" { let v = parse_float_simple(mx_s); if v > 0.0 { mx = v } }
          if vl_s != "" { vl = parse_float_simple(vl_s) }
          if vl < 0.0 { vl = 0.0 }
          if vl > mx { vl = mx }
          let frac = (vl / mx).max(0.0).min(1.0)
          let fx = Float::from_int(pb.x)
          let fy = Float::from_int(pb.y)
          let fw = Float::from_int(pb.w)
          let fh = Float::from_int(pb.h)
          let rad = Float::from_int((pb.h / 2).min(8))
          canvas.fill_round_rect(fx, fy, fw, fh, rad, @render.rgba(44, 55, 80, 255))
          if !doc.has_attr(node, "value") {
            // indeterminate：无 value 属性时画 35% 宽滑块在槽内往返滑动表示进行中
            let span_x = (fw * 0.65).max(1.0)
            let period = 1600.0
            let ph_ms = Float::from_int((anim_ms % 1600).to_int())
            let u = ph_ms / Float::from_int(period.to_int())
            // triangle wave 0 -> 1 -> 0
            let tri = if u < 0.5 { u * 2.0 } else { (1.0 - u) * 2.0 }
            let ox = span_x * tri
            canvas.fill_round_rect(fx + ox, fy, fw * 0.35, fh, rad, @render.rgba(59, 130, 246, 255))
          } else {
            let fw_fill = fw * frac
            if fw_fill > 1.0 {
              canvas.fill_round_rect(fx, fy, fw_fill, fh, rad, @render.rgba(59, 130, 246, 255))
            }
          }
        }
      }
      None => ()
    }
    return
  }
  if tag == "head" || tag == "style" || tag == "script" || tag == "meta" || tag == "title" || tag == "link" || tag == "include" {
    return
  }
  let cs = match style_map.get(node) { Some(cs) => cs; None => return }
  if cs.display.to_string() == "none" || (tag == "dialog" && !doc.has_attr(node, "open")) {
    return
  }
  if doc.has_attr(node, "popover") && !doc.has_attr(node, "open") {
    return
  }
  let b = match layout.boxes.get(node) {
    Some(b) => b
    None => {
      // 内联元素（无盒）：按行片段画背景/边框，再递归子节点（文本 run 由 text 分支绘制）。
      if cs.display.to_string() == "inline" {
        match inline_boxes_by_node.get(node) {
          Some(frags) =>
            for f in frags {
              let fb = @layout.Box::{ node: node, x: f.x, y: f.y, w: f.w, h: f.h }
              paint_bg(canvas, cs, fb, vw, vh)
              paint_border(canvas, cs, fb, vw, vh)
            }
          None => ()
        }
        for k in doc.children(node) {
          paint_node(doc, k, Some(cs), style_map, layout, canvas, vw, vh, images, anim_ms, use_cache, runs_by_node, inline_boxes_by_node)
        }
      }
      return
    }
  }
  // 视口裁剪：完全在 clip 外、且自身/子树不会溢出绘制到视口的元素整棵跳过
  // （overflow hidden/clip 裁剪子树；无 transform/阴影；非绝对/固定定位）。
  let ov = cs.overflow.to_string()
  if cs.transform.length() == 0 && tag != "hn-mesh" && tag != "hn-scene" &&
      (ov == "hidden" || ov == "clip") && cs.position.to_string() != "absolute" && cs.position.to_string() != "fixed" {
    // 把外阴影范围并入裁剪包围盒（阴影可能从盒外进入视口）。
    let mut ex0 = b.x
    let mut ey0 = b.y
    let mut ex1 = b.x + b.w
    let mut ey1 = b.y + b.h
    for sh in cs.box_shadow {
      if !sh.inset {
        let ext = sh.blur.abs().to_int() + sh.spread.abs().to_int() + 2
        let sx0 = b.x + sh.offset_x.to_int() - ext
        let sy0 = b.y + sh.offset_y.to_int() - ext
        let sx1 = b.x + b.w + sh.offset_x.to_int() + ext
        let sy1 = b.y + b.h + sh.offset_y.to_int() + ext
        if sx0 < ex0 { ex0 = sx0 }
        if sy0 < ey0 { ey0 = sy0 }
        if sx1 > ex1 { ex1 = sx1 }
        if sy1 > ey1 { ey1 = sy1 }
      }
    }
    if ex0 >= canvas.clip_x1 || ex1 <= canvas.clip_x0 || ey0 >= canvas.clip_y1 || ey1 <= canvas.clip_y0 {
      return
    }
  }
  // 伪 3D：perspective 容器 + 子卡片 transform → tilt card 渲染器
  if cs.perspective > 0.5 {
    let card = find_first_class(doc, node, "tilt-card")
    if card >= 0 {
      let card_cs = match style_map.get(card) { Some(c) => c; None => cs }
      let (rx, ry, rz, _tz) = transform_rotations(card_cs)
      let img_node = find_first_tag(doc, card, "img")
      let src = if img_node >= 0 { attr_str(doc, img_node, "src") } else { "" }
      let sp = attr_str(doc, node, "hn-gif-speed")
      gif_speed.val = if sp == "2" { 2 } else if sp == "3" { 3 } else { 1 }
      let img_opt = get_image(images, src)
      let persp = Float::from_double(cs.perspective)
      let key = "tilt|" + box_key(b) + "|" + src + "|" + rx.to_string() + "," + ry.to_string() + "," + rz.to_string() + "|" + persp.to_string()
      render_component_cached(canvas, node, b, key, false, use_cache, fn(c : @render.Canvas, vp : @render.Viewport) {
        let o = @scene.TiltCardOpts::new(vp)
        match img_opt {
          Some(img) => o.image = Some(img)
          None => ()
        }
        o.rotate_x = rx
        o.rotate_y = ry
        o.rotate_z = rz
        o.perspective = persp
        o.layers = 2
        o.shine = 0.45
        o.shadow_alpha = 0.55
        let _ = @scene.render_tilt_card(c, o)
      })
      return
    }
  }
  // HTML-in-Canvas：canvas[content="drawable"] 由编排器合成 drawable 子树快照。
  if tag == "canvas" && attr_str(doc, node, "content") == "drawable" {
    paint_one_drawable_canvas(
      doc, node, b, canvas, cs, style_map, images, anim_ms, !use_cache,
      drawable_state_ref.val.0, drawable_state_ref.val.1, drawable_state_ref.val.2,
    )
    return
  }
  // 自定义组件：整体交给对应 wasm 渲染器
  if tag == "hn-mesh" && attr_str(doc, node, "hn-tex") != "" {
    paint_html3d_plane(doc, node, b, cs, style_map, canvas, images, anim_ms, use_cache)
    return
  }
  if tag == "hn-mesh" {
    let _ = cs
    paint_image_mesh(doc, node, b, canvas, images, anim_ms, use_cache)
    return
  }
  if tag == "hn-scene" {
    paint_scene(doc, node, b, cs, style_map, canvas, images, anim_ms, use_cache)
    return
  }
  // M4：通用 CSS transform（translate/scale/rotate/perspective）→ 离屏图层 + 透视四边形合成。
  if cs.transform.length() > 0 && transform_guard.val != node && tag != "hn-mesh" && tag != "hn-scene" && b.w > 0 && b.h > 0 {
    let (m, own_persp) = transform_matrix_of(cs, vw, vh)
    // backface-visibility: hidden → 变换后法线（z 轴）背向观察者时整棵子树不绘制。
    if cs.backface_visibility.to_string() == "hidden" && m.m[10] < 0.0 {
      return
    }
    let mut persp = own_persp
    let mut pox = Float::from_int(b.x + b.w / 2)
    let mut poy = Float::from_int(b.y + b.h / 2)
    // CSS `perspective` 在父元素上作用于子元素（无自身 perspective() 时采用父级距离，消失点为父盒中心）。
    if persp <= 0.0 {
      match parent_cs {
        Some(pcs) =>
          if pcs.perspective > 0.5 {
            persp = Float::from_double(pcs.perspective)
            let pid = doc.parent(node)
            match layout.boxes.get(pid) {
              Some(pb) => {
                pox = Float::from_int(pb.x + pb.w / 2)
                poy = Float::from_int(pb.y + pb.h / 2)
              }
              None => ()
            }
          }
        None => ()
      }
    }
    let (ox, oy) = transform_origin_px(cs, b.w, b.h, vw, vh)
    let oz = transform_origin_z_px(cs, b.w, b.h)
    let (sl, sruns, siboxes) = shift_layout_subtree(doc, layout, node, b.x, b.y)
    let tmp = @render.Canvas::new(b.w, b.h)
    let old = transform_guard.val
    transform_guard.val = node
    paint_node(doc, node, None, style_map, sl, tmp, b.w, b.h, images, anim_ms, false, sruns, siboxes)
    transform_guard.val = old
    let img = tmp.to_image()
    let vp = @render.Viewport::full(canvas.width, canvas.height)
    let _ = @scene.render_css_image_layer_z(
      canvas,
      img,
      vp,
      Float::from_int(b.x),
      Float::from_int(b.y),
      Float::from_int(b.w),
      Float::from_int(b.h),
      m,
      persp,
      pox,
      poy,
      ox,
      oy,
      oz,
    )
    return
  }
  paint_ops.val += 1
  // 自身背景：box-shadow → 背景色/渐变/URL
  paint_box_shadows(canvas, cs, b, vw, vh)
  let mut do_body_bg = true
  if node == doc.body && skip_body_bg.val {
    do_body_bg = false
    skip_body_bg.val = false
  }
  if glass_bg_mode.val && (node == doc.body || node == doc.html) {
    do_body_bg = false
  }
  if do_body_bg {
    paint_bg(canvas, cs, b, vw, vh)
    paint_bg_url(canvas, cs, b, images)
  }
  // 图片（object-fit）
  if tag == "img" {
    let src = attr_str(doc, node, "src")
    match get_image(images, src) {
      Some(img) => {
        let fit = cs.object_fit.to_string()
        if fit == "cover" {
          canvas.blit_image_cover(img, b.x, b.y, b.w, b.h, @render.Filter::Bilinear)
        } else if fit == "contain" || fit == "scale-down" {
          let iw = img.width
          let ih = img.height
          if iw > 0 && ih > 0 {
            let sx = Float::from_int(b.w) / Float::from_int(iw)
            let sy = Float::from_int(b.h) / Float::from_int(ih)
            let mut sc = sx.min(sy)
            if fit == "scale-down" && sc > 1.0 {
              sc = 1.0
            }
            let dw = (Float::from_int(iw) * sc).to_int().max(1)
            let dh = (Float::from_int(ih) * sc).to_int().max(1)
            let dx = b.x + (b.w - dw) / 2
            let dy = b.y + (b.h - dh) / 2
            canvas.push_clip(b.x, b.y, b.w, b.h)
            canvas.blit_image(img, dx, dy, dw, dh, @render.Filter::Bilinear)
            canvas.pop_clip()
          }
        } else if fit == "none" {
          let iw = img.width
          let ih = img.height
          let dx = b.x + (b.w - iw) / 2
          let dy = b.y + (b.h - ih) / 2
          canvas.push_clip(b.x, b.y, b.w, b.h)
          canvas.blit_image(img, dx, dy, iw, ih, @render.Filter::Bilinear)
          canvas.pop_clip()
        } else {
          canvas.blit_image(img, b.x, b.y, b.w, b.h, @render.Filter::Bilinear)
        }
      }
      None => ()
    }
  }
  paint_border(canvas, cs, b, vw, vh)
  if invalid_nodes.contains(node) {
    canvas.stroke_round_rect(Float::from_int(b.x), Float::from_int(b.y), Float::from_int(b.w), Float::from_int(b.h), 4.0, 2.0, @render.rgba(255, 77, 79, 255))
  }
  // 表单控件：绘制 value/placeholder/option/textarea 文本（无子节点文本 run）。
  if tag == "input" || tag == "select" || tag == "textarea" {
    let mut txt = ""
    if tag == "input" {
      txt = attr_str(doc, node, "value")
      if txt == "" && !(ime_target_node.val == node && ime_marked_text.val != "") { txt = attr_str(doc, node, "placeholder") }
    } else if tag == "textarea" {
      txt = doc.text_content(node)
      if txt == "" { txt = attr_str(doc, node, "value") }
    } else {
      let mut first_opt = -1
      for k in doc.children(node) {
        if doc.is_element(k) && doc.tag(k) == "option" {
          if first_opt < 0 { first_opt = k }
          if doc.has_attr(k, "selected") { first_opt = k; break }
        }
      }
      if first_opt >= 0 {
        txt = doc.text_content(first_opt)
      }
    }
    let is_range = tag == "input" && attr_str(doc, node, "type").to_lower() == "range"
    let has_ime_prev = ime_target_node.val == node && ime_marked_text.val != ""
    if (txt != "" || has_ime_prev) && cs.font_size > 0 && !is_range {
      let fs = cs.font_size.to_int().max(1)
      let baseline = if tag == "textarea" { b.y + 6 + fs } else { b.y + (b.h + fs) / 2 - 1 }
      let (disp_txt, cur_cp, mlen) = preview_text_with_ime(doc, node, txt)
      canvas.push_clip(b.x, b.y, b.w, b.h)
      if input_sel_active_for(node) {
        let sv0 = to_layout_style(cs, b.w.max(1), b.h.max(1))
        let w_a = measure_text_styled(@text.text_prefix_chars(disp_txt, in_sel_a.val), sv0).width
        let w_b = measure_text_styled(@text.text_prefix_chars(disp_txt, in_sel_b.val), sv0).width
        canvas.fill_rect(b.x + 6 + w_a, b.y + 2, (w_b - w_a).max(2), (b.h - 4).max(2), @render.rgba(45, 105, 215, 165))
      }
      draw_text_run(canvas, disp_txt, b.x + 6, baseline, cs)
      if has_ime_prev {
        // 下划线：组合串范围 [cur_cp - mlen, cur_cp)
        let sv = to_layout_style(cs, b.w.max(1), b.h.max(1))
        let w0 = measure_text_styled(@text.text_prefix_chars(disp_txt, cur_cp - mlen), sv).width
        let w1 = measure_text_styled(@text.text_prefix_chars(disp_txt, cur_cp), sv).width
        canvas.fill_rect(b.x + 6 + w0, baseline + 2, (w1 - w0).max(2), 1, alpha_color(paint_color(cs.color), cs.opacity))
      }
      if text_cursor_node.val == node && tag != "select" {
        let cp = cur_cp.min(@text.text_char_count(disp_txt)).max(0)
        let sv = to_layout_style(cs, b.w.max(1), b.h.max(1))
        let pre_w = measure_text_styled(@text.text_prefix_chars(disp_txt, cp), sv).width
        let cx_cur = b.x + 6 + pre_w
        let cy0 = baseline - fs - 2
        let cy1 = baseline + 2
        canvas.fill_rect(cx_cur, cy0.max(b.y), 1, (cy1 - cy0).max(6).min(b.h - 4), alpha_color(paint_color(cs.color), cs.opacity))
      }
      canvas.pop_clip()
    }
    if is_range {
      let min_v = attr_float(doc, node, "min", 0.0)
      let max_v = attr_float(doc, node, "max", 100.0)
      let cur_v = attr_float(doc, node, "value", min_v)
      let frac = if max_v > min_v { ((cur_v - min_v) / (max_v - min_v)).max(0.0).min(1.0) } else { 0.0 }
      let track_y = b.y + b.h / 2 - 2
      canvas.fill_round_rect(Float::from_int(b.x + 4), Float::from_int(track_y), Float::from_int((b.w - 8).max(4)), 4.0, 2.0, @render.rgba(56, 73, 117, 255))
      let fill_w = (Float::from_int(b.w - 8) * Float::from_double(frac)).to_int().max(0)
      if fill_w > 0 {
        canvas.fill_round_rect(Float::from_int(b.x + 4), Float::from_int(track_y), Float::from_int(fill_w), 4.0, 2.0, paint_color(cs.color))
      }
      let thumb_x = b.x + 4 + (Float::from_int(b.w - 12) * Float::from_double(frac)).to_int()
      canvas.fill_round_rect(Float::from_int(thumb_x), Float::from_int(b.y + 3), 12.0, Float::from_int(b.h - 6), 6.0, @render.rgba(220, 230, 255, 255))
    }
    if tag == "input" && (attr_str(doc, node, "type").to_lower() == "checkbox") {
      let sz = (b.h - 6).max(10).min(18)
      let bx = b.x + 4
      let by = b.y + (b.h - sz) / 2
      canvas.fill_round_rect(Float::from_int(bx), Float::from_int(by), Float::from_int(sz), Float::from_int(sz), 2.0, paint_color(cs.color))
      if doc.has_attr(node, "checked") {
        canvas.fill_round_rect(Float::from_int(bx + 3), Float::from_int(by + 3), Float::from_int((sz - 6).max(2)), Float::from_int((sz - 6).max(2)), 1.0, @render.rgba(255, 255, 255, 255))
      }
    }
  }
  if tag == "li" {
    paint_list_marker(doc, node, b, cs, layout, canvas, vw, vh)
  }
  // 子节点
  let ov_s = cs.overflow.to_string()
  let clipped = ov_s == "hidden" || ov_s == "clip" || ov_s == "scroll" || ov_s == "auto"
  if clipped {
    canvas.push_clip(b.x, b.y, b.w, b.h)
  }
  let details_closed = tag == "details" && !doc.has_attr(node, "open")
  let all_order = paint_child_order(doc, node, cs, style_map, layout, vw, vh)
  let order : Array[Int] = []
  for c in all_order {
    if !details_closed || doc.tag(c) == "summary" { order.push(c) }
  }
  let skip_form_children = tag == "select" || tag == "textarea" || tag == "input"
  if !skip_form_children {
    for k in order {
      paint_node(doc, k, Some(cs), style_map, layout, canvas, vw, vh, images, anim_ms, use_cache, runs_by_node, inline_boxes_by_node)
    }
  }
  if clipped {
    canvas.pop_clip()
  }
}

let drawable_state_ref : Ref[(Int, Int, Int)] = { val: (-1, -1, -1) }

fn paint_document(
  doc : @dom.Document,
  style_map : @style.ComputedStyles,
  layout : @layout.Layout,
  canvas : @render.Canvas,
  vw : Int,
  vh : Int,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  use_cache : Bool,
  hover_id? : Int,
  active_id? : Int,
  focus_id? : Int,
) -> Unit {
  drawable_clear_placed()
  html3d_clear()
  scene3d_multi_clear()
  drawable_state_ref.val = (
    hover_id.unwrap_or(-1),
    active_id.unwrap_or(-1),
    focus_id.unwrap_or(-1),
  )
  gif_clock_ms.val = anim_ms
  // 整页底色：用 body 背景；若首个 body 子元素已整屏不透明铺底（典型 .page），跳过清屏（省一次全屏写）。
  let body_bg = match style_map.get(doc.body) {
    Some(cs) => {
      match paint_bg_gradient(cs) {
        Some((c0, _c1, _a)) => c0
        None => paint_bg_color(cs)
      }
    }
    None => @render.hex(0x070A18)
  }
  let mut covered = false
  for k in doc.children(doc.body) {
    if doc.is_element(k) {
      match style_map.get(k) {
        Some(cs) =>
          if cs.display.to_string() != "none" {
            let opaque = match paint_bg_gradient(cs) {
              Some((c0, _c1, _a)) => c0.a >= 255
              None => paint_bg_color(cs).a >= 255
            }
            if opaque {
              match layout.boxes.get(k) {
                Some(b) => if b.x <= 0 && b.y <= 0 && b.w >= vw && b.h >= vh { covered = true }
                None => ()
              }
            }
          }
        None => ()
      }
      if covered { break }
    }
  }
  skip_body_bg.val = false
  paint_ops.val = 0
  if glass_bg_mode.val {
    canvas.clear(@render.rgba(0, 0, 0, 0))
    skip_body_bg.val = true
  } else if body_bg.a > 0 && !covered {
    canvas.clear(body_bg)
    // 若 body 背景就是刚清屏的纯色（无渐变/图片/圆角/透明度），paint_node 里可跳过重复整屏填充。
    match style_map.get(doc.body) {
      Some(cs) => {
        match paint_bg_gradient(cs) {
          None => {
            match cs.background_image {
              @css.BackgroundImage::NoImage => {
                let cc = paint_bg_color(cs)
                if cc.a >= 255 && cs.opacity >= 0.999 && paint_border_radius_box(cs, vw, vh) == 0 {
                  skip_body_bg.val = true
                }
              }
              _ => ()
            }
          }
          Some(_) => ()
        }
      }
      None => ()
    }
  }
  let runs_by_node : Map[Int, Array[@layout.TextRun]] = Map([])
  for r in layout.text_runs {
    if r.x >= canvas.clip_x1 || r.x + r.width <= canvas.clip_x0 ||
        r.baseline - r.height >= canvas.clip_y1 || r.baseline <= canvas.clip_y0 {
      continue
    }
    match runs_by_node.get(r.node) {
      Some(arr) => arr.push(r)
      None => runs_by_node.set(r.node, [r])
    }
  }
  let inline_boxes_by_node : Map[Int, Array[@layout.InlineBox]] = Map([])
  for b in layout.inline_boxes {
    if b.x >= canvas.clip_x1 || b.x + b.w <= canvas.clip_x0 ||
        b.y >= canvas.clip_y1 || b.y + b.h <= canvas.clip_y0 {
      continue
    }
    match inline_boxes_by_node.get(b.node) {
      Some(arr) => arr.push(b)
      None => inline_boxes_by_node.set(b.node, [b])
    }
  }
  paint_node(
    doc,
    doc.body,
    None,
    style_map,
    layout,
    canvas,
    vw,
    vh,
    images,
    anim_ms,
    use_cache,
    runs_by_node,
    inline_boxes_by_node,
  )
  draw_selection_overlay(doc, layout, canvas)
  draw_scrollbars(doc, layout, style_map, canvas)
  paint_select_popup(doc, style_map, layout, canvas, vw, vh)
  let hov_tt = match hover_id { Some(h) => h; None => -1 }
  paint_validation_bubbles(layout, canvas, vw, vh)
  paint_hover_tooltip(doc, hov_tt, layout, canvas, vw, vh)
  // 发布近似绘制操作计数（daemon dump / CLI 健康自检；非 display list 精确指令数）。
  let s = paint_ops.val.to_string()
  let b = to_byte_array(s)
  let _ = app_publish_dump(b, b.length())
}

fn parse_float_simple(s : String) -> Float {
  let str_s = s.trim().to_owned()
  let mut ip = 0
  let mut sign = 1
  let arr = str_s.to_array()
  let mut i = 0
  if i < arr.length() && arr[i] == '-' { sign = -1; i += 1 }
  let mut v : Float = 0.0
  while i < arr.length() && arr[i] != '.' {
    let d = arr[i].to_int() - 48
    if d < 0 || d > 9 { break }
    v = v * 10.0 + Float::from_int(d)
    i += 1
  }
  let mut scale : Float = 0.1
  if i < arr.length() && arr[i] == '.' {
    i += 1
    while i < arr.length() {
      let d = arr[i].to_int() - 48
      if d < 0 || d > 9 { break }
      v = v + Float::from_int(d) * scale
      scale = scale * 0.1
      i += 1
    }
  }
  Float::from_int(sign) * v
}

fn paint_validation_bubbles(layout : @layout.Layout, canvas : @render.Canvas, vw : Int, vh : Int) -> Unit {
  if invalid_msgs.is_empty() { return }
  for node_id, msg in invalid_msgs {
    let b = match layout.boxes.get(node_id) { Some(bb) => bb; None => continue }
    let txt = @text.text_prefix_chars(msg, 40)
    let st_txt : @layout.StyleView = { ..@layout.StyleView::default(), font_size: 12 }
    let tw = measure_text_styled(txt, st_txt).width
    let bw = (tw + 16).max(110)
    let bh = 24
    let mut bx = b.x
    if bx + bw > vw - 4 { bx = (vw - 4 - bw).max(4) }
    let mut by = b.y + b.h + 4
    if by + bh > vh - 4 && b.y - bh - 4 >= 0 { by = b.y - bh - 4 }
    let fx = Float::from_int(bx)
    let fy = Float::from_int(by)
    canvas.fill_round_rect(fx, fy, Float::from_int(bw), Float::from_int(bh), 6.0, @render.rgba(58, 18, 26, 245))
    canvas.stroke_round_rect(fx, fy, Float::from_int(bw), Float::from_int(bh), 6.0, 1.0, @render.rgba(255, 92, 99, 245))
    draw_text(canvas, bx + 8, by + 16, txt, @render.rgba(255, 170, 175, 255), 1)
  }
}
