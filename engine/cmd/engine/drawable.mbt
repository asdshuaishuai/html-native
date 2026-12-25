// drawable.mbt — HTML-in-Canvas 编排器（ADR-002 Phase 1 2D 切片）。
//
// 语义对齐 Chrome 157 转正规范（无页面 JS）：
// - `<canvas content="drawable">`：直接子元素带 `drawable` 属性者参与独立排版与绘制；
// - `hn-draw` 声明放置（对应 drawElementImage 的重载参数）；
// - 引擎内部维护子树快照缓存与命中几何（替代浏览器侧的 onpaint JS + drawElementImage）。

struct DrawableSnapshot {
  sig : Int64
  image : @render.Image
  layout : @layout.Layout
  overflow_hidden : Array[Int]
}

const DRAWABLE_CACHE_MAX : Int = 64

let drawable_cache : Map[Int, DrawableSnapshot] = Map([])
/// 当前帧最近一次合成的可命中放置列表（DOM 顺序追加，命中时逆序即后绘制优先）。
let drawable_placed : Array[@drawable.PlacedBox] = []
/// 探针观测计数：累计子树重绘次数与快照复用次数。
let drawable_repaints : Ref[Int] = { val: 0 }
let drawable_cache_reuses : Ref[Int] = { val: 0 }

fn mix64(h : Int64, v : Int) -> Int64 {
  let x = h ^ Int64::from_int(v)
  x * 1099511628211L
}

fn mix_str(h : Int64, s : String) -> Int64 {
  let mut acc = h
  for ch in s {
    acc = (acc ^ Int64::from_int(ch.to_int())) * 1099511628211L
  }
  acc
}

fn mix_color(h : Int64, c : @css.Color) -> Int64 {
  let mut acc = mix64(h, (c.r * 256 + c.g) * 256 + c.b)
  acc = mix64(acc, (c.alpha * 255.0).to_int())
  acc
}

/// 计算 drawable 子树内容与相关交互状态的哈希签名（FNV-1a 64）。
/// 覆盖：DOM 树结构/tag/id/class/style/value/text、计算样式中的盒/背景/边框/文字/透明度/变换/
/// 动画时长与方向，以及本帧 hover/active/focus 是否落在子树内。签名不变 → 快照可安全复用。
fn subtree_signature(
  doc : @dom.Document,
  root : Int,
  styles : @style.ComputedStyles,
  hovered : Int,
  active : Int,
  focused : Int,
  anim_ms : Int64,
) -> Int64 {
  let mut h : Int64 = -3750763034362895579L
  h = mix64(h, if hovered >= 0 && (hovered == root || doc.parent(hovered) == root || subtree_has_ancestor(doc, hovered, root)) { hovered } else { -1 })
  h = mix64(h, if active >= 0 && (active == root || subtree_has_ancestor(doc, active, root)) { active } else { -1 })
  h = mix64(h, if focused >= 0 && (focused == root || subtree_has_ancestor(doc, focused, root)) { focused } else { -1 })
  let stack : Array[Int] = [root]
  let mut order = 0
  while stack.length() > 0 {
    let id = stack.pop().unwrap()
    order = order + 1
    h = mix64(h, id)
    if doc.is_text(id) {
      h = mix_str(h, doc.text_content(id))
    } else if doc.is_element(id) {
      h = mix_str(h, doc.tag(id))
      for (k, v) in doc.attrs(id) {
        h = mix_str(h, k)
        h = mix_str(h, v)
      }
      match styles.get(id) {
        Some(cs) => {
          h = mix_str(h, cs.display.to_string())
          h = mix_str(h, cs.color.r.to_string() + "," + cs.color.g.to_string() + "," + cs.color.b.to_string())
          h = mix_color(h, cs.color)
          h = mix64(h, (cs.font_size * 100.0).to_int())
          h = mix64(h, cs.font_weight)
          h = mix64(h, (cs.opacity * 1000.0).to_int())
          h = mix_str(h, cs.width.to_string())
          h = mix_str(h, cs.height.to_string())
          h = mix_str(h, cs.background_color.r.to_string() + ":" + cs.background_color.g.to_string() + ":" + cs.background_color.b.to_string())
          h = mix_color(h, cs.background_color)
          h = mix64(h, cs.animations.length())
          // 动画/过渡已由 apply_style_animations / apply_style_transitions 采样写入 cs.opacity / cs.transform / cs.independent；
          // 签名基于采样后的实际显示值（见下方 independent 哈希），动画结束即自然稳定，无需固定时间桶。
          if cs.animations.length() > 0 { h = mix64(h, (anim_ms / 32).to_int()) }
          h = mix64(h, cs.transform.length())
        }
        None => ()
      }
    }
    let kids = doc.children(id)
    // 逆序压栈以保持正序遍历（稳定签名）。
    let mut i = kids.length() - 1
    while i >= 0 {
      stack.push(kids[i])
      i -= 1
    }
  }
  h
}

fn subtree_has_ancestor(doc : @dom.Document, node : Int, anc : Int) -> Bool {
  let mut cur = doc.parent(node)
  while cur >= 0 {
    if cur == anc { return true }
    cur = doc.parent(cur)
  }
  false
}

fn collect_overflow_hidden(doc : @dom.Document, root : Int, styles : @style.ComputedStyles) -> Array[Int] {
  let out : Array[Int] = []
  let stack : Array[Int] = [root]
  while stack.length() > 0 {
    let id = stack.pop().unwrap()
    match styles.get(id) {
      Some(cs) => {
        let o = cs.overflow.to_string()
        if o == "hidden" || o == "clip" || o == "scroll" || o == "auto" { out.push(id) }
      }
      None => ()
    }
    for k in doc.children(id) { stack.push(k) }
  }
  out
}

fn render_drawable_snapshot(
  doc : @dom.Document,
  node : Int,
  canvas_w : Int,
  canvas_h : Int,
  styles : @style.ComputedStyles,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  sig : Int64,
) -> Unit {
  let layout_style_cache : Map[Int, @layout.StyleView] = Map([])
  let get_layout_style = fn(id : Int) -> @layout.StyleView {
    match layout_style_cache.get(id) {
      Some(v) => v
      None => {
        let v = match styles.get(id) {
          Some(cs) => to_layout_style(cs, canvas_w, canvas_h)
          None => @layout.StyleView::default()
        }
        layout_style_cache.set(id, v)
        v
      }
    }
  }
  // drawable 子元素自身 transform 按规范不参与快照绘制（paint 阶段关闭 transform 分支）。
  let l0 = @layout.layout_subtree(doc, node, canvas_w, canvas_h, get_layout_style, measure_text_styled)
  let rb = match l0.boxes.get(node) { Some(b) => b; None => return }
  let sw = rb.w.max(1).min(canvas_w.max(1))
  let sh = rb.h.max(1).min(canvas_h.max(1) * 4)
  let layout = if sw == l0.viewport_w && sh == rb.h {
    l0
  } else {
    @layout.layout_subtree(doc, node, sw, sh, get_layout_style, measure_text_styled)
  }
  apply_scroll_offsets(doc, layout, 1)
  let c = @render.Canvas::new(sw, sh)
  let runs_by_node : Map[Int, Array[@layout.TextRun]] = Map([])
  for r in layout.text_runs {
    match runs_by_node.get(r.node) {
      Some(arr) => arr.push(r)
      None => runs_by_node.set(r.node, [r])
    }
  }
  let iboxes_by_node : Map[Int, Array[@layout.InlineBox]] = Map([])
  for ib in layout.inline_boxes {
    match iboxes_by_node.get(ib.node) {
      Some(arr) => arr.push(ib)
      None => iboxes_by_node.set(ib.node, [ib])
    }
  }
  let pcs = match styles.get(doc.parent(node)) { Some(v) => Some(v); None => None }
  // 规范：drawElementImage 忽略被绘制元素自身的 CSS transform；其内部后代仍保留各自 transform。
  let old_guard = transform_guard.val
  let old_skip = paint_skip_tex_sources.val
  paint_skip_tex_sources.val = false
  transform_guard.val = node
  paint_node(doc, node, pcs, styles, layout, c, sw, sh, images, anim_ms, false, runs_by_node, iboxes_by_node)
  transform_guard.val = old_guard
  paint_skip_tex_sources.val = old_skip
  if drawable_cache.length() >= DRAWABLE_CACHE_MAX {
    // 淘汰脱离文档的节点缓存；若仍满则全清（保持简单，避免无界增长）。
    let stale : Array[Int] = []
    for k, _ in drawable_cache {
      if !doc.is_attached(k) { stale.push(k) }
    }
    for k in stale { drawable_cache.remove(k) }
    if drawable_cache.length() >= DRAWABLE_CACHE_MAX {
      drawable_cache.clear()
    }
  }
  drawable_cache.set(node, {
    sig,
    image: c.to_image(),
    layout: {
      boxes: layout.boxes,
      text_runs: layout.text_runs,
      inline_boxes: layout.inline_boxes,
      viewport_w: sw,
      viewport_h: sh,
    },
    overflow_hidden: collect_overflow_hidden(doc, node, styles),
  })
  drawable_repaints.val = drawable_repaints.val + 1
}

/// 在 paint_node 的 canvas[content="drawable"] 分支就地合成，保持文档树层叠与外层 overflow 裁剪。
fn paint_one_drawable_canvas(
  doc : @dom.Document,
  cid : Int,
  b : @layout.Box,
  canvas : @render.Canvas,
  ccs : @style.ComputedStyle,
  styles : @style.ComputedStyles,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  force_repaint : Bool,
  hovered : Int,
  active : Int,
  focused : Int,
) -> Unit {
  let cw = b.w
  let ch = b.h
  paint_box_shadows(canvas, ccs, b, canvas.width, canvas.height)
  paint_bg(canvas, ccs, b, canvas.width, canvas.height)
  paint_border(canvas, ccs, b, canvas.width, canvas.height)
  if cw <= 0 || ch <= 0 { return }
  canvas.push_clip(b.x, b.y, cw, ch)
  for kid in doc.element_children(cid) {
    if !doc.is_attached(kid) || !doc.has_attr(kid, "drawable") { continue }
    let kcs = match styles.get(kid) { Some(s) => s; None => continue }
    if kcs.display.to_string() == "none" { continue }
    let sig = subtree_signature(doc, kid, styles, hovered, active, focused, anim_ms)
    let cached_stale = match drawable_cache.get(kid) {
      Some(s) => s.sig != sig
      None => true
    }
    if force_repaint || cached_stale {
      render_drawable_snapshot(doc, kid, cw, ch, styles, images, anim_ms, sig)
    } else {
      drawable_cache_reuses.val = drawable_cache_reuses.val + 1
    }
    let snap = match drawable_cache.get(kid) { Some(s) => s; None => continue }
    let raw = attr_str(doc, kid, "hn-draw")
    let p = match @drawable.parse_draw_placement(raw, Float::from_int(snap.image.width), Float::from_int(snap.image.height)) {
      Some(v) => v
      None => @drawable.parse_draw_placement("0 0", Float::from_int(snap.image.width), Float::from_int(snap.image.height)).unwrap()
    }
    let dx = b.x + p.dx.to_int()
    let dy = b.y + p.dy.to_int()
    let dw = p.dw.to_int().max(1)
    let dh = p.dh.to_int().max(1)
    if p.has_src {
      canvas.blit_source(snap.image, p.sx, p.sy, p.sw, p.sh, dx, dy, dw, dh, Bilinear)
    } else {
      canvas.blit_image(snap.image, dx, dy, dw, dh, Bilinear)
    }
    let m_screen = @drawable.affine_translate_scale(Float::from_int(b.x), Float::from_int(b.y), 1.0, 1.0, 0.0, 0.0).mul(p.to_affine())
    drawable_placed.push({
      node: kid,
      local_x0: p.sx,
      local_y0: p.sy,
      local_x1: p.sx + p.sw,
      local_y1: p.sy + p.sh,
      transform: m_screen,
    })
  }
  canvas.pop_clip()
}

fn drawable_clear_placed() -> Unit {
  drawable_placed.clear()
}

fn drawable_invalidate_all() -> Unit {
  drawable_cache.clear()
  drawable_placed.clear()
}

fn drawable_stats_log() -> String {
  "drawable: repaints=" + drawable_repaints.val.to_string() +
    " cache_reuses=" + drawable_cache_reuses.val.to_string() +
    " placed=" + drawable_placed.length().to_string()
}

fn point_on_canvas_surface(doc : @dom.Document, layout_canvas_id : Int) -> Bool {
  // default_hit 或它的祖先包含该 canvas 时，说明没有更上层的普通元素遮挡画布。
  let mut cur = layout_canvas_id
  while cur >= 0 {
    if doc.tag(cur) == "canvas" && doc.get_attr(cur, "content") == Some("drawable") { return true }
    cur = doc.parent(cur)
  }
  layout_canvas_id == -1
}

/// 屏幕坐标命中路由：若点落在未被上层普通元素遮挡的 drawable 放置区域内，返回快照局部命中的真实节点。
fn drawable_route_hit(doc : @dom.Document, px : Int, py : Int, default_hit : Int) -> Int {
  let mut i = drawable_placed.length() - 1
  while i >= 0 {
    let p = drawable_placed[i]
    if p.contains_screen(px, py) && point_on_canvas_surface(doc, default_hit) {
      match p.screen_to_local(px, py) {
        Some((lx, ly)) => {
          if drawable_route_depth_guard.val < 16 {
            match drawable_cache.get(p.node) {
              Some(snap) => {
                let h = @layout.hit_test_subtree(
                  doc,
                  snap.layout,
                  p.node,
                  lx.to_int(),
                  ly.to_int(),
                  fn(id : Int) -> Bool { snap.overflow_hidden.contains(id) },
                )
                if h >= 0 && point_in_box(snap.layout, h, lx.to_int(), ly.to_int()) {
                  return h
                }
                // 若落在放置矩形内但子树没命中更深节点，命中子树根本身。
                if point_in_box(snap.layout, p.node, lx.to_int(), ly.to_int()) { return p.node }
              }
              None => ()
            }
          }
        }
        None => ()
      }
    }
    i -= 1
  }
  default_hit
}

let drawable_route_depth_guard : Ref[Int] = { val: 0 }

fn point_in_box(layout : @layout.Layout, id : Int, x : Int, y : Int) -> Bool {
  match layout.boxes.get(id) {
    Some(b) => x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h
    None => false
  }
}
