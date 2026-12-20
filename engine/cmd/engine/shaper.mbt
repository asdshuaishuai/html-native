// shaper.mbt — M2 宿主文本服务接入（hn:os/text ABI v0.3）：
// shape 缓存 / 字形栅格缓存 / alpha 字形合成；宿主不可用时回退 text.mbt 位图字体。
// 契约见 engine/README.md。

let host_text_avail : Ref[Int] = Ref(-1)
let shape_cache : Map[String, @text.ShapedRun?] = Map([])
let glyph_cache : Map[String, @text.GlyphBitmap] = Map([])

// M4 纯 wasm 文本路径（opt-in：<meta name="hn-font" content="Arial.ttf">）：
// 字体字节经 hn:os/app.asset 加载，engine/font 度量/光栅；不依赖宿主 hn:os/text。
let wasm_fonts : Ref[Array[@font.Font]] = { val: [] }
let wasm_font_weights : Ref[Array[Int]] = { val: [] }
let wasm_glyph_cache : Map[String, @font.RasterGlyph] = Map([])
// cp|weightbucket -> (font_index, advance_units, glyph_id)；避免每个 token 逐字符重复 cmap/advance。
let wasm_char_cache : Map[String, (Int, Int, Int)] = Map([])

pub fn set_wasm_fonts(fs : Array[@font.Font], ws : Array[Int]) -> Unit {
  wasm_fonts.val = fs
  wasm_font_weights.val = ws
}

fn wasm_font_ready() -> Bool {
  wasm_fonts.val.length() > 0
}

/// 在 fallback 链中找第一个能覆盖 cp 的字体（advance 存在）；优先匹配字重桶（>=600 粗体）。
fn font_advance_for(fonts : Array[@font.Font], weights : Array[Int], cp : Int, weight : Int) -> (Int, @font.Font, Int)? {
  let want_bold = weight >= 600
  let mut pass = 0
  while pass < 2 {
    let mut i = 0
    while i < fonts.length() {
      let is_bold = weights.length() > i && weights[i] >= 600
      if pass == 1 || is_bold == want_bold {
        match fonts[i].advance(cp) {
          Some(a) => return Some((i, fonts[i], a))
          None => ()
        }
      }
      i += 1
    }
    pass += 1
  }
  None
}

fn wasm_char_info(fonts : Array[@font.Font], weights : Array[Int], cp : Int, weight : Int) -> (Int, @font.Font, Int, Int)? {
  let bucket = if weight >= 600 { "b" } else { "r" }
  let key = cp.to_string() + "|" + bucket
  match wasm_char_cache.get(key) {
    Some((fi, adv, gid)) => {
      if fi >= 0 && fi < fonts.length() {
        return Some((fi, fonts[fi], adv, gid))
      }
    }
    None => ()
  }
  match font_advance_for(fonts, weights, cp, weight) {
    Some((fi, f, a)) => {
      let gid = f.glyph_id(cp)
      wasm_char_cache.set(key, (fi, a, gid))
      Some((fi, f, a, gid))
    }
    None => {
      wasm_char_cache.set(key, (-1, 0, 0))
      None
    }
  }
}

struct WasmItem {
  fi : Int
  f : @font.Font
  a : Int
  gid : Int
  cp : Int
}

let wasm_items_cache : Map[String, Array[WasmItem]] = Map([])

fn wasm_items(text : String, fonts : Array[@font.Font], weights : Array[Int], weight : Int) -> Array[WasmItem] {
  let ckey = text + "|" + weight.to_string()
  match wasm_items_cache.get(ckey) {
    Some(v) => return v
    None => ()
  }
  let items : Array[WasmItem] = []
  for ch in text {
    let cp = ch.to_int()
    match wasm_char_info(fonts, weights, cp, weight) {
      Some((fi, f, a, gid)) => items.push({ fi, f, a, gid, cp })
      None => items.push({ fi: -1, f: fonts[0], a: 0, gid: 0, cp })
    }
  }
  if wasm_items_cache.length() < 4096 {
    wasm_items_cache.set(ckey, items)
  }
  items
}

fn draw_alpha_bitmap(
  canvas : @render.Canvas,
  alpha : Bytes,
  w : Int,
  h : Int,
  x : Int,
  y : Int,
  color : @render.Color,
) -> Unit {
  if w <= 0 || h <= 0 || color.a <= 0 {
    return
  }
  let mut gy = 0
  while gy < h {
    let yy = y + gy
    if yy >= canvas.clip_y0 && yy < canvas.clip_y1 {
      let mut gx = 0
      while gx < w {
        let xx = x + gx
        if xx >= canvas.clip_x0 && xx < canvas.clip_x1 {
          let cov = alpha[gy * w + gx].to_int()
          if cov > 0 {
            let a = (cov * color.a + 127) / 255
            if a > 0 {
              blend_px(canvas, xx, yy, color.r, color.g, color.b, a)
            }
          }
        }
        gx += 1
      }
    }
    gy += 1
  }
}

fn is_rtl_cp(cp : Int) -> Bool {
  (cp >= 0x590 && cp <= 0x5FF) || (cp >= 0x600 && cp <= 0x6FF) || (cp >= 0x750 && cp <= 0x77F) ||
  (cp >= 0x8A0 && cp <= 0x8FF) || (cp >= 0xFB50 && cp <= 0xFDFF) || (cp >= 0xFE70 && cp <= 0xFEFF)
}

fn is_rtl_text(text : String) -> Bool {
  let mut has = false
  for ch in text {
    let cp = ch.to_int()
    if cp == 32 || cp == 9 || cp == 10 || cp == 13 || cp == 0x200F || cp == 0x200E { continue }
    if is_rtl_cp(cp) { has = true } else { return false }
  }
  has
}

fn has_rtl_text(text : String) -> Bool {
  for ch in text {
    if is_rtl_cp(ch.to_int()) { return true }
  }
  false
}

/// 简化 BiDi：纯 RTL 整段逆序；混合文本按 LTR 基序，反转连续 RTL 片段（不含中性空格）。
fn visual_items(items : Array[WasmItem], text : String) -> Array[WasmItem] {
  if items.length() <= 1 { return items }
  if is_rtl_text(text) {
    let rev : Array[WasmItem] = []
    let mut i = items.length() - 1
    while i >= 0 { rev.push(items[i]); i -= 1 }
    return rev
  }
  let out : Array[WasmItem] = []
  let mut i = 0
  while i < items.length() {
    if is_rtl_cp(items[i].cp) {
      let mut j = i
      while j < items.length() && is_rtl_cp(items[j].cp) { j += 1 }
      let mut k = j - 1
      while k >= i { out.push(items[k]); k -= 1 }
      i = j
    } else {
      out.push(items[i])
      i += 1
    }
  }
  out
}

fn draw_wasm_run(
  canvas : @render.Canvas,
  fonts : Array[@font.Font],
  weights : Array[Int],
  weight : Int,
  family : String,
  italic : Bool,
  text : String,
  x : Int,
  baseline : Int,
  color : @render.Color,
  fs : Int,
) -> Unit {
  let size_d = Float::from_int(fs).to_double()
  let mut pen = x
  let mut prev_fi = -1
  let mut prev_gid = 0
  let items0 = wasm_items(text, fonts, weights, weight)
  let rtl = has_rtl_text(text)
  let items = visual_items(items0, text)
  let mut ii = 0
  while ii < items.length() {
    let it = items[ii]
    if it.fi >= 0 {
      let f = it.f
      let mut gid = it.gid
      let mut a = it.a
      let mut consume = 1
      if gid > 0 {
        let next : Array[Int] = []
        let mut jj = ii + 1
        while jj < items.length() && items[jj].fi == it.fi && next.length() < 8 {
          next.push(items[jj].gid)
          jj += 1
        }
        let (lg, n) = f.ligature(gid, next)
        if n > 0 {
          gid = lg
          consume = n
          a = match f.advance_gid(lg) { Some(v) => v; None => a }
        }
      }
      if !rtl && prev_fi == it.fi && prev_gid > 0 && gid > 0 {
        let k = f.kern(prev_gid, gid)
        if k != 0 {
          pen += (Float::from_int(k) * Float::from_int(fs) / Float::from_int(f.units_per_em())).to_int()
        }
      }
      prev_fi = it.fi
      prev_gid = gid
      let key = gid.to_string() + "|" + fs.to_string() + "|" + it.fi.to_string()
      let mut gopt : @font.RasterGlyph? = wasm_glyph_cache.get(key)
      if gopt is None {
        gopt = f.raster_glyph_gid(gid, size_d)
        match gopt {
          Some(g) => if wasm_glyph_cache.length() < 8192 { wasm_glyph_cache.set(key, g) }
          None => ()
        }
      }
      match gopt {
        Some(g) => {
          draw_alpha_bitmap(canvas, g.alpha, g.width, g.height, pen + g.bearing_x, baseline - g.bearing_y, color)
          pen += g.advance
        }
        None => {
          let adv = (Float::from_int(a) * Float::from_int(fs) / Float::from_int(f.units_per_em()) + (0.5 : Float)).to_int()
          pen += adv.max(0)
        }
      }
      ii += consume
    } else {
      match shape_host_text(it.cp.unsafe_to_char().to_string(), family, fs, weight, italic) {
        Some(run) => {
          let mut hpen = pen
          for g in run.glyphs {
            match glyph_host(g.font_id, g.glyph_id, fs * 256) {
              Some(bm) => draw_glyph_bitmap(canvas, bm, hpen + bm.bearing_x + g.x_offset_q8 / 256, baseline - bm.bearing_y, color)
              None => ()
            }
            hpen += g.advance_q8 / 256
          }
          pen = hpen
        }
        None => pen += (Float::from_int(fs) * (0.55 : Float)).to_int().max(0)
      }
      ii += 1
    }
  }
}

fn host_text_available() -> Bool {
  if host_text_avail.val < 0 {
    host_text_avail.val = if text_available() == 1 { 1 } else { 0 }
  }
  host_text_avail.val == 1
}

fn font_italic_of(cs : @style.ComputedStyle) -> Bool {
  let s = cs.font_style.to_string()
  s == "italic" || s == "oblique"
}

fn shape_host_text(
  text : String,
  family : String,
  font_size : Int,
  weight : Int,
  italic : Bool,
) -> @text.ShapedRun? {
  if !host_text_available() {
    return None
  }
  if text == "" {
    return None
  }
  let size_q8 = font_size * 256
  let key = @text.shape_key(text, family, size_q8, weight, italic)
  match shape_cache.get(key) {
    Some(v) => return v
    None => ()
  }
  let tb = to_byte_array(text)
  let fb = to_byte_array(family)
  let cap = 32 + (tb.length() + 1) * 24
  let out : FixedArray[Byte] = FixedArray::make(cap, 0)
  let rc = text_shape(tb, tb.length(), fb, fb.length(), size_q8, weight, if italic { 1 } else { 0 }, out, cap)
  let res = if rc > 32 {
    @text.decode_shape(out, rc)
  } else if rc == 32 {
    @text.decode_shape(out, 32)
  } else {
    None
  }
  shape_cache.set(key, res)
  res
}

fn glyph_host(font_id : Int, glyph_id : Int, size_q8 : Int) -> @text.GlyphBitmap? {
  if !host_text_available() {
    return None
  }
  let key = @text.glyph_key(font_id, glyph_id, size_q8)
  match glyph_cache.get(key) {
    Some(bm) => return Some(bm)
    None => ()
  }
  let px = size_q8 / 256
  let mut cap = 16 + (px * 2 + 24) * (px * 2 + 24)
  let mut attempt = 0
  let mut res : @text.GlyphBitmap? = None
  let mut done = false
  while !done && attempt < 3 {
    let out : FixedArray[Byte] = FixedArray::make(cap, 0)
    let rc = text_raster_glyph(font_id, glyph_id, size_q8, out, cap)
    if rc >= 16 {
      res = @text.decode_glyph_bitmap(out, rc)
      done = true
    } else if rc == -2 && attempt < 2 {
      cap = cap * 2
      attempt += 1
    } else {
      done = true
    }
  }
  match res {
    Some(bm) => if glyph_cache.length() < 8192 { glyph_cache.set(key, bm) }
    None => ()
  }
  res
}

fn blend_px(
  canvas : @render.Canvas,
  x : Int,
  y : Int,
  r : Int,
  g : Int,
  b : Int,
  a : Int,
) -> Unit {
  if x < canvas.clip_x0 || x >= canvas.clip_x1 || y < canvas.clip_y0 || y >= canvas.clip_y1 {
    return
  }
  let px = canvas.pixels
  let i = (y * canvas.width + x) * 4
  if a >= 255 {
    px[i] = r.to_byte()
    px[i + 1] = g.to_byte()
    px[i + 2] = b.to_byte()
    px[i + 3] = b'\xFF'
    return
  }
  if a <= 0 {
    return
  }
  let da = px[i + 3].to_int()
  if da == 0 {
    px[i] = r.to_byte()
    px[i + 1] = g.to_byte()
    px[i + 2] = b.to_byte()
    px[i + 3] = a.to_byte()
    return
  }
  let sa = Float::from_int(a) / 255.0
  let inv : Float = 1.0 - sa
  if da == 255 {
    px[i] = ((Float::from_int(px[i].to_int()) * inv + Float::from_int(r) * sa) + 0.5).to_int().to_byte()
    px[i + 1] = ((Float::from_int(px[i + 1].to_int()) * inv + Float::from_int(g) * sa) + 0.5).to_int().to_byte()
    px[i + 2] = ((Float::from_int(px[i + 2].to_int()) * inv + Float::from_int(b) * sa) + 0.5).to_int().to_byte()
    px[i + 3] = b'\xFF'
  } else {
    let da_s = Float::from_int(da) / 255.0
    let oa = sa + da_s * inv
    if oa > 0.0 {
      let inv_oa : Float = 1.0 / oa
      px[i] = (((Float::from_int(r) * sa + Float::from_int(px[i].to_int()) * da_s * inv) * inv_oa) + 0.5).to_int().to_byte()
      px[i + 1] = (((Float::from_int(g) * sa + Float::from_int(px[i + 1].to_int()) * da_s * inv) * inv_oa) + 0.5).to_int().to_byte()
      px[i + 2] = (((Float::from_int(b) * sa + Float::from_int(px[i + 2].to_int()) * da_s * inv) * inv_oa) + 0.5).to_int().to_byte()
      px[i + 3] = (oa * 255.0 + 0.5).to_int().to_byte()
    }
  }
}

fn draw_glyph_bitmap(
  canvas : @render.Canvas,
  bm : @text.GlyphBitmap,
  x : Int,
  y : Int,
  color : @render.Color,
) -> Unit {
  if bm.width <= 0 || bm.height <= 0 || color.a <= 0 {
    return
  }
  let mut gy = 0
  while gy < bm.height {
    let yy = y + gy
    if yy >= canvas.clip_y0 && yy < canvas.clip_y1 {
      let mut gx = 0
      while gx < bm.width {
        let xx = x + gx
        if xx >= canvas.clip_x0 && xx < canvas.clip_x1 {
          let cov = bm.alpha[gy * bm.width + gx].to_int()
          if cov > 0 {
            let a = (cov * color.a + 127) / 255
            if a > 0 {
              blend_px(canvas, xx, yy, color.r, color.g, color.b, a)
            }
          }
        }
        gx += 1
      }
    }
    gy += 1
  }
}

// 绘制一段文本 run（宿主 shape + glyph 缓存；不可用时回退位图）。
// `x` 为 run 左边，`baseline` 为基线 y；颜色/字体取自父元素 computed style。
pub fn draw_text_run(
  canvas : @render.Canvas,
  text : String,
  x : Int,
  baseline : Int,
  cs : @style.ComputedStyle,
) -> Unit {
  let fs = cs.font_size.to_int()
  let color = alpha_color(paint_color(cs.color), cs.opacity)
  if color.a <= 0 {
    return
  }
  if wasm_fonts.val.length() > 0 {
    draw_wasm_run(canvas, wasm_fonts.val, wasm_font_weights.val, cs.font_weight, cs.font_family, font_italic_of(cs), text, x, baseline, color, fs)
    return
  }
  let mut drew = false
  if host_text_available() {
    match shape_host_text(text, cs.font_family, fs, cs.font_weight, font_italic_of(cs)) {
      Some(run) => {
        let mut pen = x
        for g in run.glyphs {
          match glyph_host(g.font_id, g.glyph_id, fs * 256) {
            Some(bm) => {
              draw_glyph_bitmap(
                canvas,
                bm,
                pen + bm.bearing_x + g.x_offset_q8 / 256,
                baseline - bm.bearing_y,
                color,
              )
            }
            None => ()
          }
          pen += g.advance_q8 / 256
        }
        drew = true
      }
      None => ()
    }
  }
  if !drew {
    let s = font_scale(fs)
    draw_text(canvas, x, baseline - FONT_H * s, text, color, s)
  }
}

/// 布局文本度量：优先宿主 shape（ascent/descent/advance）；不可用/失败回退位图。
pub fn measure_text_styled(text : String, st : @layout.StyleView) -> @layout.TextMetrics {
  let fs = if st.font_size < 1 { 1 } else { st.font_size }
  if wasm_fonts.val.length() > 0 {
    let fonts = wasm_fonts.val
    let f0 = fonts[0]
    let size_d = Float::from_int(fs).to_double()
    let mut w = 0.0
    let mut prev_fi = -1
    let mut prev_gid = 0
    let mut asc = f0.ascent_px(size_d).to_int().max(1)
    let mut desc = f0.descent_px(size_d).to_int().max(0)
    let items = visual_items(wasm_items(text, fonts, wasm_font_weights.val, st.font_weight), text)
    let rtl = has_rtl_text(text)
    let mut ii = 0
    while ii < items.length() {
      let it = items[ii]
      if it.fi >= 0 {
        let f = it.f
        let mut gid = it.gid
        let mut a = it.a
        let mut consume = 1
        if gid > 0 {
          let next : Array[Int] = []
          let mut jj = ii + 1
          while jj < items.length() && items[jj].fi == it.fi && next.length() < 8 {
            next.push(items[jj].gid)
            jj += 1
          }
          let (lg, n) = f.ligature(gid, next)
          if n > 0 {
            gid = lg
            consume = n
            a = match f.advance_gid(lg) { Some(v) => v; None => a }
          }
        }
        if !rtl && prev_fi == it.fi && prev_gid > 0 && gid > 0 {
          w += Float::from_int(f.kern(prev_gid, gid)).to_double() * size_d / Float::from_int(f.units_per_em()).to_double()
        }
        prev_fi = it.fi
        prev_gid = gid
        w += Float::from_int(a).to_double() * size_d / Float::from_int(f.units_per_em()).to_double()
        ii += consume
      } else {
        match shape_host_text(it.cp.unsafe_to_char().to_string(), st.font_family, fs, st.font_weight, st.font_italic) {
          Some(run) => {
            w += Float::from_int((run.total_advance_q8 + 128) / 256).to_double()
            let ha = (run.ascent_q8 + 128) / 256
            let hd = (run.descent_q8 + 128) / 256
            if ha > asc { asc = ha }
            if hd > desc { desc = hd }
          }
          None => w += size_d * 0.55
        }
        ii += 1
      }
    }
    return { width: w.to_int().max(0), height: (asc + desc).max(1), ascent: asc, descent: desc }
  }
  if host_text_available() {
    // 短 ASCII（≤12 字节）：宿主 fast path 本身就是逐字符 advance 求和（无 kerning）；
    // 这里按字符调用 shape_host_text（字符级缓存）再求和，避免为每个唯一 token 调一次宿主。
    let mut ascii = text.length() > 0 && text.length() <= 12
    if ascii {
      for ch in text {
        let c = ch.to_int()
        if c < 32 || c > 126 {
          ascii = false
          break
        }
      }
    }
    if ascii {
      let mut total_q8 = 0
      let mut asc_q8 = 0
      let mut desc_q8 = 0
      let mut ok = true
      let mut first = true
      for ch in text {
        match shape_host_text(ch.to_string(), st.font_family, fs, st.font_weight, st.font_italic) {
          Some(run) => {
            total_q8 += run.total_advance_q8
            if first {
              asc_q8 = run.ascent_q8
              desc_q8 = run.descent_q8
              first = false
            }
          }
          None => { ok = false; break }
        }
      }
      if ok && !first {
        let width = ((total_q8 + 128) / 256).max(0)
        let asc = (asc_q8 + 128) / 256
        let desc = (desc_q8 + 128) / 256
        return { width, height: asc + desc, ascent: asc, descent: desc }
      }
    }
    match shape_host_text(text, st.font_family, fs, st.font_weight, st.font_italic) {
      Some(run) => {
        let width = ((run.total_advance_q8 + 128) / 256).max(0)
        let asc = (run.ascent_q8 + 128) / 256
        let desc = (run.descent_q8 + 128) / 256
        return { width, height: asc + desc, ascent: asc, descent: desc }
      }
      None => ()
    }
  }
  let s = font_scale(fs)
  let w = text_width(text, s)
  let h = FONT_H * s
  { width: w, height: h, ascent: h, descent: 0 }
}
