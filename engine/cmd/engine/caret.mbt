// caret.mbt — 计算聚焦输入框光标的屏幕 CSS 像素矩形（供原生 IME 候选窗锚点定位）。
// 覆盖三种宿主环境：普通 2D 文档流、canvas[content="drawable"] 快照放置、3D HTML 活纹理面板。

let caret_last_sig : Ref[String] = { val: "" }

fn local_caret_in_snapshot(l : @layout.Layout, styles : @style.ComputedStyles, focused : Int, txt : String, cp : Int) -> (Float, Float, Float, Float) {
  let b = match l.boxes.get(focused) { Some(v) => v; None => return (0.0, 0.0, 2.0, 18.0) }
  let fs = match styles.get(focused) { Some(cs) => cs.font_size.to_int().max(10); None => 13 }
  let cs = match styles.get(focused) { Some(v) => v; None => return (Float::from_int(b.x), Float::from_int(b.y), 2.0, 18.0) }
  let sv = to_layout_style(cs, b.w.max(1), b.h.max(1))
  let sub = @text.text_prefix_chars(txt, cp.min(@text.text_char_count(txt)).max(0))
  let tw = measure_text_styled(sub, sv).width
  let fs_f = Float::from_int(fs)
  (Float::from_int(b.x + 6 + tw), Float::from_int(b.y + (b.h - fs) / 2 - 1), 2.0, fs_f + 4.0)
}

fn update_ime_caret_anchor(doc : @dom.Document, styles : @style.ComputedStyles, layout : @layout.Layout, focused : Int, w : Int, h : Int) -> Unit {
  if focused < 0 || !doc.is_attached(focused) || (doc.tag(focused) != "input" && doc.tag(focused) != "textarea") {
    return
  }
  let txt = field_text_of(doc, focused)
  let cp = if text_cursor_node.val == focused { text_cursor_pos.val } else { @text.text_char_count(txt) }

  // Case A: drawable inside a canvas[content="drawable"] placement (2D transform)
  let droot = drawable_root_of_node(doc, focused)
  if droot >= 0 {
    for p in drawable_placed {
      if p.node == droot {
        match drawable_cache.get(droot) {
          Some(snap) => {
            let (lx, ly, lw, lh) = local_caret_in_snapshot(snap.layout, styles, focused, txt, cp)
            let (sx, sy) = p.transform.apply(lx, ly)
            publish_caret_rect(sx.to_int(), sy.to_int(), lw.to_int(), lh.to_int())
            return
          }
          None => ()
        }
      }
    }
  }

  // Case B: 3D HTML plane (standalone <hn-mesh hn-tex>) — find panel whose root contains focused.
  for panel in html3d_panels {
    if focused == panel.root || subtree_has_ancestor(doc, focused, panel.root) {
      let (lx, ly, lw, lh) = local_caret_in_snapshot(compute_html3d_local_layout(doc, panel.root, styles, panel.snap_w, panel.snap_h), styles, focused, txt, cp)
      let u : Float = lx / Float::from_int(panel.snap_w)
      let v : Float = ly / Float::from_int(panel.snap_h)
      let mx : Float = (u - 0.5) * panel.plane_w
      let my : Float = (0.5 - v) * panel.plane_h
      let wp = panel.model.transform_point(@scene.vec3(mx, my, 0.0))
      let vp_mat = @scene.Camera::perspective(panel.eye, panel.target, @scene.vec3(0.0, 1.0, 0.0), panel.fov_y, 0.1, 100.0).view_proj(panel.aspect)
      let clip = vp_mat.transform_vec4({ x: wp.x, y: wp.y, z: wp.z, w: 1.0 })
      if clip.w.abs() > 0.000001 {
        let sx = panel.vp_x + (clip.x / clip.w + 1.0) * 0.5 * panel.vp_w
        let sy = panel.vp_y + (1.0 - clip.y / clip.w) * 0.5 * panel.vp_h
        publish_caret_rect(sx.to_int(), sy.to_int(), lw.to_int().max(2), lh.to_int().max(12))
        return
      }
    }
  }

  // Case C: normal 2D document flow (box coordinates already include scroll offsets).
  let fb = match layout.boxes.get(focused) { Some(v) => v; None => return }
  let fs = match styles.get(focused) { Some(cs) => cs.font_size.to_int().max(10); None => 13 }
  let cs2 = match styles.get(focused) { Some(v) => v; None => return }
  let sv = to_layout_style(cs2, fb.w.max(1), fb.h.max(1))
  let tw = measure_text_styled(@text.text_prefix_chars(txt, cp.min(@text.text_char_count(txt)).max(0)), sv).width
  publish_caret_rect(fb.x + 6 + tw, fb.y + (fb.h - fs) / 2 - 1, 2, fs + 4)
}

fn publish_caret_rect(x : Int, y : Int, w : Int, h : Int) -> Unit {
  let sig = x.to_string() + "," + y.to_string() + "," + w.to_string() + "," + h.to_string()
  if sig != caret_last_sig.val {
    caret_last_sig.val = sig
    log_str("caret: " + sig)
    let _ = window_caret_rect(x, y, w.max(1), h.max(10))
  }
}
