// pipeline_cache.mbt — Phase 1 增量样式/布局缓存（安全短路版）。
//
// 两级缓存（以正确性为绝对前提，只在可证明不影响结果时复用）：
// 1. 样式复用：DOM 版本、视口、外部/内嵌 CSS 文本均未变，且 (hovered/active/focused) 未变，
//    或者变化的伪类在全部 CSS 文本中根本未出现 → 复用上次未采样动画的基础 ComputedStyles；
// 2. 布局短路：若 DOM 版本/视口/布局相关计算样式签名与上次完全一致 → 跳过 layout_document 全量重排，
//    直接复用未偏移的原始布局（滚动偏移每次在外层派生副本上叠加，绝不污染缓存）。

struct StyleCacheState {
  mut dom_version : Int
  mut vw : Int
  mut vh : Int
  mut css_text_hash : Int
  mut hover : Int
  mut active : Int
  mut focus : Int
  mut css_has_hover : Bool
  mut css_has_active : Bool
  mut css_has_focus : Bool
  mut base_styles : @style.ComputedStyles?
  mut layout_sig : Int64
  mut raw_layout : @layout.Layout?
  mut hits_style : Int
  mut hits_layout : Int
}

let pipe_cache : Ref[StyleCacheState] = { val: {
  dom_version: -1, vw: -1, vh: -1, css_text_hash: 0,
  hover: -2, active: -2, focus: -2,
  css_has_hover: true, css_has_active: true, css_has_focus: true,
  base_styles: None, layout_sig: -1L, raw_layout: None,
  hits_style: 0, hits_layout: 0,
} }

fn fnv_hash_str(s : String) -> Int {
  let mut h : Int64 = -3750763034362895579L
  for ch in s {
    h = (h ^ Int64::from_int(ch.to_int())) * 1099511628211L
  }
  h.to_int()
}

fn contains_ci(s : String, needle : String) -> Bool {
  s.to_lower().contains(needle)
}

fn style_hash_num(h : Int64, x : Int) -> Int64 {
  (h ^ Int64::from_int(x)) * 1099511628211L
}

fn style_hash_f(h : Int64, x : Double) -> Int64 {
  style_hash_num(h, (x * 100.0).to_int())
}

/// 计算影响布局的样式签名（不含 opacity/color/background/transform/box-shadow 等纯绘制属性）。
fn compute_layout_style_sig(doc : @dom.Document, styles : @style.ComputedStyles) -> Int64 {
  let mut h : Int64 = 14695981L
  let ids = doc.elements()
  h = style_hash_num(h, ids.length())
  for id in ids {
    if !doc.is_attached(id) { continue }
    match styles.get(id) {
      Some(cs) => {
        h = style_hash_str_id(h, cs.display.to_string())
        h = style_hash_str_id(h, cs.position.to_string())
        h = style_hash_num(h, (cs.box_sizing.to_string() == "border-box").to_int())
        h = style_hash_num(h, cs.z_index)
        h = style_hash_str_id(h, cs.width.to_string())
        h = style_hash_str_id(h, cs.height.to_string())
        h = style_hash_str_id(h, cs.min_width.to_string())
        h = style_hash_str_id(h, cs.max_width.to_string())
        h = style_hash_str_id(h, cs.min_height.to_string())
        h = style_hash_str_id(h, cs.max_height.to_string())
        h = style_hash_str_id(h, cs.top.to_string())
        h = style_hash_str_id(h, cs.left.to_string())
        for m in cs.margin { h = style_hash_str_id(h, m.to_string()) }
        for p in cs.padding { h = style_hash_str_id(h, p.to_string()) }
        h = style_hash_str_id(h, cs.flex_direction.to_string())
        h = style_hash_str_id(h, cs.flex_wrap.to_string())
        h = style_hash_str_id(h, cs.justify_content.to_string())
        h = style_hash_str_id(h, cs.align_items.to_string())
        h = style_hash_f(h, cs.flex_grow)
        h = style_hash_str_id(h, cs.flex_basis.to_string())
        h = style_hash_str_id(h, cs.gap.to_string())
        h = style_hash_f(h, cs.font_size)
        h = style_hash_num(h, cs.font_weight)
        h = style_hash_str_id(h, cs.font_family)
        h = style_hash_f(h, cs.line_height)
        h = style_hash_str_id(h, cs.text_align.to_string())
        h = style_hash_str_id(h, cs.white_space.to_string())
        h = style_hash_str_id(h, cs.object_fit.to_string())
        h = style_hash_f(h, cs.aspect_ratio)
      }
      None => ()
    }
  }
  h
}

fn style_hash_str_id(h : Int64, s : String) -> Int64 {
  let mut acc = h
  for ch in s {
    acc = (acc ^ Int64::from_int(ch.to_int())) * 1099511628211L
  }
  acc
}

fn gather_css_texts(doc : @dom.Document, external_css : Array[String]) -> String {
  let sb = StringBuilder()
  for s in external_css { sb.write_string(s); sb.write_char('\n') }
  for b in @html.style_blocks(doc) { sb.write_string(b.text); sb.write_char('\n') }
  for id in doc.elements() {
    match doc.get_attr(id, "style") {
      Some(st) => { sb.write_string(st); sb.write_char('\n') }
      None => ()
    }
  }
  sb.to_string()
}

/// 浅拷贝 Layout 结构（复用未偏移的 boxes/runs/iboxes 拷贝，供 apply_scroll_offsets 安全叠加）。
fn clone_layout_for_shift(l : @layout.Layout) -> @layout.Layout {
  let nb : Map[Int, @layout.Box] = Map([])
  for k, v in l.boxes { nb.set(k, v) }
  { boxes: nb, text_runs: l.text_runs.copy(), inline_boxes: l.inline_boxes.copy(), viewport_w: l.viewport_w, viewport_h: l.viewport_h }
}


/// 比较两份 StyleView 是否完全相等（用于验证部分伪类重算未改变受影响节点的布局输入）。
fn layout_view_eq(a : @layout.StyleView, b : @layout.StyleView) -> Bool {
  a.display == b.display && a.position == b.position &&
  a.flex_direction == b.flex_direction && a.flex_wrap == b.flex_wrap &&
  a.justify_content == b.justify_content && a.align_items == b.align_items &&
  a.gap == b.gap && a.row_gap == b.row_gap && a.column_gap == b.column_gap &&
  a.width == b.width && a.height == b.height && a.min_width == b.min_width &&
  a.min_height == b.min_height && a.max_width == b.max_width && a.max_height == b.max_height &&
  a.padding_left == b.padding_left && a.padding_top == b.padding_top &&
  a.padding_right == b.padding_right && a.padding_bottom == b.padding_bottom &&
  a.margin_left == b.margin_left && a.margin_top == b.margin_top &&
  a.margin_right == b.margin_right && a.margin_bottom == b.margin_bottom &&
  a.left == b.left && a.top == b.top && a.right == b.right && a.bottom == b.bottom &&
  a.overflow_hidden == b.overflow_hidden && a.font_size == b.font_size && a.inline == b.inline &&
  a.font_family == b.font_family && a.font_weight == b.font_weight && a.font_italic == b.font_italic &&
  a.line_height == b.line_height && a.text_align == b.text_align && a.white_space == b.white_space &&
  a.flex_grow == b.flex_grow && a.flex_shrink == b.flex_shrink && a.flex_basis == b.flex_basis &&
  a.inline_block == b.inline_block && a.border_box == b.border_box
}

fn compute_and_paint_cached(
  doc : @dom.Document,
  images : Map[String, @render.Image],
  canvas : @render.Canvas,
  w : Int,
  h : Int,
  hovered : Int,
  active : Int,
  focused : Int,
  anim_ms : Int64,
  use_cache : Bool,
  external_css : Array[String],
) -> (@style.ComputedStyles, @layout.Layout) {
  let pc = pipe_cache.val
  let dv = doc.version()
  let ctext = gather_css_texts(doc, external_css)
  let chash = fnv_hash_str(ctext)
  let has_h = contains_ci(ctext, ":hover")
  let has_a = contains_ci(ctext, ":active")
  let has_f = contains_ci(ctext, ":focus")
  let has_anim = contains_ci(ctext, "@keyframes") || contains_ci(ctext, "transition:") || contains_ci(ctext, "transition :") || contains_ci(ctext, "animation:")

  let dom_changed = dv != pc.dom_version || w != pc.vw || h != pc.vh || chash != pc.css_text_hash
  let hover_chain_same = hovered == pc.hover || self_and_anc_chain_eq(doc, pc.hover, hovered)
  // Active pseudo state is also based on ancestor chain (is_self_or_ancestor).
  let active_chain_same = active == pc.active || self_and_anc_chain_eq(doc, pc.active, active)
  let hover_diff = !hover_chain_same && has_h
  let active_diff = !active_chain_same && has_a
  let focus_diff = focused != pc.focus && has_f
  let pseudo_changed = hover_diff || active_diff || focus_diff

  // If only pseudo chains changed and we have a synced base_styles matching (pc.hover, pc.active, pc.focus):
  let cache_on = pipe_cache_enabled_ref.val
  let can_partial_pseudo = cache_on && !dom_changed && pseudo_changed && pc.base_styles.is_some()
  let can_reuse_clean = cache_on && !dom_changed && !pseudo_changed && pc.base_styles.is_some()

  let t_style0 = now_ms()
  let mut reused_style_flag = false
  // 无动画/transition 时样式值不会被原地修改，可与 base_styles 共享引用以消除每帧 8000 元素克隆与 GC 压力。
  let mut shared_clean_ref = false
  let mut pseudo_layout_unchanged = false
  let styles : @style.ComputedStyles = if can_reuse_clean {
    reused_style_flag = true
    if !has_anim {
      shared_clean_ref = true
      match pc.base_styles { Some(bs) => bs; None => @style.compute_page_styles(doc, external_css, @style.StyleEnv::new().with_viewport(w, h)) }
    } else {
      match pc.base_styles { Some(bs) => bs.clone_values(); None => @style.compute_page_styles(doc, external_css, @style.StyleEnv::new().with_viewport(w, h)) }
    }
  } else if can_partial_pseudo {
    let target_styles = match pc.base_styles { Some(bs) => bs.clone_values(); None => @style.compute_page_styles(doc, external_css, @style.StyleEnv::new().with_viewport(w, h)) }
    let affected : Array[Int] = []
    collect_self_and_anc(doc, pc.hover, affected)
    collect_self_and_anc(doc, hovered, affected)
    collect_self_and_anc(doc, pc.active, affected)
    collect_self_and_anc(doc, active, affected)
    collect_self_and_anc(doc, pc.focus, affected)
    collect_self_and_anc(doc, focused, affected)
    affected.sort()
    let uniq_aff : Array[Int] = []
    for n in affected { if uniq_aff.length() == 0 || uniq_aff[uniq_aff.length() - 1] != n { uniq_aff.push(n) } }
    let old_views : Array[@layout.StyleView] = []
    if pc.raw_layout.is_some() {
      for n in uniq_aff {
        old_views.push(match target_styles.get(n) { Some(cs) => to_layout_style(cs, w, h); None => @layout.StyleView::default() })
      }
    }
    let env2 = @style.StyleEnv::new().with_viewport(w, h).with_hover(hovered).with_active(active).with_focus(focused)
    if @style.recompute_pseudo_nodes(doc, external_css, target_styles, env2, affected) {
      reused_style_flag = true
      if old_views.length() == uniq_aff.length() && pc.raw_layout.is_some() {
        let mut same_l = true
        for i, n in uniq_aff {
          let nv = match target_styles.get(n) { Some(cs) => to_layout_style(cs, w, h); None => @layout.StyleView::default() }
          if !layout_view_eq(old_views[i], nv) { same_l = false; break }
        }
        pseudo_layout_unchanged = same_l
      }
      if !has_anim {
        shared_clean_ref = true
        pc.base_styles = Some(target_styles)
        target_styles
      } else {
        pc.base_styles = Some(target_styles.clone_values())
        target_styles
      }
    } else {
      let fresh = @style.compute_page_styles(doc, external_css, env2)
      pc.base_styles = Some(if has_anim { fresh.clone_values() } else { fresh })
      if !has_anim { shared_clean_ref = true }
      fresh
    }
  } else {
    let env2 = @style.StyleEnv::new().with_viewport(w, h).with_hover(hovered).with_active(active).with_focus(focused)
    let fresh = @style.compute_page_styles(doc, external_css, env2)
    pc.base_styles = Some(if has_anim { fresh.clone_values() } else { fresh })
    if !has_anim { shared_clean_ref = true }
    fresh
  }
  if !shared_clean_ref {
    apply_style_animations(doc, styles, anim_ms)
    apply_style_transitions(doc, styles, anim_ms)
  }
  let t_style1 = now_ms()

  // 注意：若复用的 base_styles 在上一帧被 apply_style_transitions 原地修改了 cs.opacity/transform，
  // 仅影响 paint 阶段；布局签名只用布局字段，不受影响。
  // 当干净样式复用成立（DOM/视口/CSS/伪类链均未变）时，动画/过渡仅改 opacity/transform（不进 StyleView），
  // 布局必然不变，直接复用，省去每帧为 8000 节点分配数十万个临时字符串的签名计算（消除 p95 抖动尖峰）。
  let clean_reuse_no_layout_change = cache_on && !dom_changed && (can_reuse_clean || pseudo_layout_unchanged) && pc.raw_layout.is_some()
  let ls_sig = if clean_reuse_no_layout_change { pc.layout_sig } else { compute_layout_style_sig(doc, styles) }
  let can_reuse_layout = clean_reuse_no_layout_change || (cache_on && !dom_changed && pc.raw_layout.is_some() && pc.layout_sig == ls_sig)

  let (out_layout, raw_l) = if can_reuse_layout {
    pc.hits_layout = pc.hits_layout + 1
    let raw = match pc.raw_layout { Some(r) => r; None => @layout.layout_document(doc, w, h, fn(_i : Int) { @layout.StyleView::default() }, measure_text_styled) }
    if scroll_offsets.is_empty() {
      (raw, raw)
    } else {
      let cpy = clone_layout_for_shift(raw)
      (cpy, raw)
    }
  } else {
    let layout_style_cache : Map[Int, @layout.StyleView] = Map([])
    let get_layout_style = fn(id : Int) -> @layout.StyleView {
      match layout_style_cache.get(id) {
        Some(v) => v
        None => {
          let v = match styles.get(id) {
            Some(cs) => to_layout_style(cs, w, h)
            None => @layout.StyleView::default()
          }
          layout_style_cache.set(id, v)
          v
        }
      }
    }
    let l_new = @layout.layout_document(doc, w, h, get_layout_style, measure_text_styled)
    (if scroll_offsets.is_empty() { l_new } else { clone_layout_for_shift(l_new) }, l_new)
  }
  apply_scroll_offsets(doc, out_layout, 1)
  let t_layout1 = now_ms()
  paint_document(doc, styles, out_layout, canvas, w, h, images, anim_ms, use_cache, hover_id=hovered, active_id=active, focus_id=focused)
  let t_paint1 = now_ms()

  pc.dom_version = dv
  pc.vw = w; pc.vh = h; pc.css_text_hash = chash
  pc.hover = hovered; pc.active = active; pc.focus = focused
  pc.layout_sig = ls_sig
  pc.raw_layout = Some(raw_l)
  pc.hits_style = if reused_style_flag { pc.hits_style + 1 } else { pc.hits_style }

  if perf_log.val || log_frame_timing.val {
    log_str("perf-full: style_ms=" + (t_style1 - t_style0).to_string() + " layout_ms=" + (t_layout1 - t_style1).to_string() +
      " paint_ms=" + (t_paint1 - t_layout1).to_string() + " total_ms=" + (t_paint1 - t_style0).to_string() +
      " reuse_style=" + (if reused_style_flag { "1" } else { "0" }) + " reuse_layout=" + (if can_reuse_layout { "1" } else { "0" }))
  }
  (styles, out_layout)
}

let log_frame_timing : Ref[Bool] = { val: false }
let pipe_cache_enabled_ref : Ref[Bool] = { val: true }

fn self_and_anc_chain_eq(doc : @dom.Document, a : Int, b : Int) -> Bool {
  let mut x = a
  let mut y = b
  while true {
    if x != y { return false }
    if x < 0 { return true }
    x = doc.parent(x)
    y = doc.parent(y)
  }
  true
}

fn collect_self_and_anc(doc : @dom.Document, start : Int, out : Array[Int]) -> Unit {
  let mut cur = start
  while cur >= 0 {
    if !out.contains(cur) { out.push(cur) }
    cur = doc.parent(cur)
  }
}

