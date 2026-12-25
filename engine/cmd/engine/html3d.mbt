// html3d.mbt — 3D HTML 活纹理（ADR-002 Phase 2 首切片）：
// `<hn-mesh geo="plane" hn-tex="#domId" ...>` 把 DOM 子树快照作为 3D 平面活纹理渲染，
// 并通过射线-平面精确求交 + 逆矩阵映射回 DOM 局部坐标实现真实 HTML 控件命中。

struct Html3DPanel {
  root : Int
  plane_w : Float
  plane_h : Float
  /// 局部坐标（世界尺寸）→ 世界坐标 → 视口像素用的矩阵。
  model : @scene.Mat4
  eye : @scene.Vec3
  target : @scene.Vec3
  fov_y : Float
  aspect : Float
  vp_x : Float
  vp_y : Float
  vp_w : Float
  vp_h : Float
  snap_w : Int
  snap_h : Int
}

let html3d_panels : Array[Html3DPanel] = []

fn is_tex_source_ref(doc : @dom.Document, node : Int) -> Bool {
  match doc.get_attr(node, "id") {
    Some(iv) => {
      let want = "#" + iv
      for el in doc.elements_by_attr("hn-tex") {
        if !doc.is_attached(el) { continue }
        match doc.get_attr(el, "hn-tex") {
          Some(tv) => if tv == want || tv == iv { return true }
          None => ()
        }
      }
      false
    }
    None => false
  }
}

fn find_node_by_ref(doc : @dom.Document, ref_s : String) -> Int {
  let id_str = if ref_s.has_prefix("#") { ref_s[1:].to_owned() } else { ref_s }
  match doc.by_id(id_str) {
    Some(id) => if doc.is_attached(id) { id } else { -1 }
    None => -1
  }
}

/// 将 DOM 子树渲染为快照位图（复用 drawable 快照缓存；若子树不在 canvas drawable 下也可独立成像）。
fn html_tex_image_for(
  doc : @dom.Document,
  root : Int,
  styles : @style.ComputedStyles,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  tex_w : Int,
  tex_h : Int,
) -> (@render.Image, Int, Int) {
  // 按 (尺寸, 签名) 缓存活纹理快照。
  let sig = subtree_signature(doc, root, styles, -1, -1, -1, anim_ms)
  // 把缓存 key 与尺寸结合在一个 Map 中存独立快照：
  match html3d_snap_cache.get(root) {
    Some((w, h, s, img)) =>
      if w == tex_w && h == tex_h && s == sig {
        return (img, w, h)
      }
    None => ()
  }
  let render_into : @render.Canvas = @render.Canvas::new(tex_w.max(1), tex_h.max(1))
  let l = @layout.layout_subtree(doc, root, tex_w.max(1), tex_h.max(1), fn(id : Int) -> @layout.StyleView {
    match styles.get(id) { Some(cs) => to_layout_style(cs, tex_w, tex_h); None => @layout.StyleView::default() }
  }, measure_text_styled)
  let runs_by_node : Map[Int, Array[@layout.TextRun]] = Map([])
  for r in l.text_runs {
    match runs_by_node.get(r.node) {
      Some(arr) => arr.push(r)
      None => runs_by_node.set(r.node, [r])
    }
  }
  let iboxes_by_node : Map[Int, Array[@layout.InlineBox]] = Map([])
  for ib in l.inline_boxes {
    match iboxes_by_node.get(ib.node) {
      Some(arr) => arr.push(ib)
      None => iboxes_by_node.set(ib.node, [ib])
    }
  }
  let pcs = match styles.get(doc.parent(root)) { Some(v) => Some(v); None => None }
  let old_guard = transform_guard.val
  let old_skip = paint_skip_tex_sources.val
  paint_skip_tex_sources.val = false
  transform_guard.val = root
  paint_node(doc, root, pcs, styles, l, render_into, tex_w.max(1), tex_h.max(1), images, anim_ms, false, runs_by_node, iboxes_by_node)
  transform_guard.val = old_guard
  paint_skip_tex_sources.val = old_skip
  let img = render_into.to_image()
  if html3d_snap_cache.length() > 32 { html3d_snap_cache.clear() }
  html3d_snap_cache.set(root, (tex_w, tex_h, sig, img))
  html3d_last_local_pts.clear()
  for id in doc.elements() {
    if doc.has_attr(id, "hn-probe") && doc.is_attached(id) {
      match l.boxes.get(id) {
        Some(b) => html3d_last_local_pts.set(attr_str(doc, id, "id"), (b.x + b.w / 2, b.y + b.h / 2))
        None => ()
      }
    }
  }
  html3d_tex_renders.val = html3d_tex_renders.val + 1
  (img, tex_w.max(1), tex_h.max(1))
}

let html3d_snap_cache : Map[Int, (Int, Int, Int64, @render.Image)] = Map([])
let html3d_tex_renders : Ref[Int] = { val: 0 }
let html3d_last_local_pts : Map[String, (Int, Int)] = Map([])

fn html3d_clear() -> Unit {
  html3d_panels.clear()
}

/// 渲染独立 `<hn-mesh geo="plane" hn-tex="#id">` 3D 平面，并记录面板 3D 参数供命中测试。
fn paint_html3d_plane(
  doc : @dom.Document,
  node : Int,
  b : @layout.Box,
  cs : @style.ComputedStyle,
  styles : @style.ComputedStyles,
  canvas : @render.Canvas,
  images : Map[String, @render.Image],
  anim_ms : Int64,
  use_cache : Bool,
) -> Unit {
  let tex_ref = attr_str(doc, node, "hn-tex")
  let root = find_node_by_ref(doc, tex_ref)
  if root < 0 {
    log_str("html3d: target not found: " + tex_ref)
    canvas.fill_rect(b.x, b.y, b.w, b.h, @render.hex(0x2A1A2E))
    return
  }
  // 活纹理默认像素分辨率：按目标 DOM 快照原始 CSS 尺寸（或显式 tex-width/tex-height 覆盖）。
  let mut tex_w = attr_int(doc, node, "tex-width", 0)
  let mut tex_h = attr_int(doc, node, "tex-height", 0)
  if tex_w <= 0 || tex_h <= 0 {
    match styles.get(root) {
      Some(rcs) => {
        let rsv = to_layout_style(rcs, b.w.max(1), b.h.max(1))
        if tex_w <= 0 { tex_w = if rsv.width > 0 { rsv.width } else { 360 } }
        if tex_h <= 0 { tex_h = if rsv.height > 0 { rsv.height } else { 220 } }
      }
      None => {
        if tex_w <= 0 { tex_w = 360 }
        if tex_h <= 0 { tex_h = 220 }
      }
    }
  }
  tex_w = tex_w.min(2048).max(32)
  tex_h = tex_h.min(2048).max(32)
  let (img, sw, sh) = html_tex_image_for(doc, root, styles, images, anim_ms, tex_w, tex_h)

  // 世界尺寸：默认宽 2.4，高按贴图宽高比保持，或由 plane-w/plane-h 指定。
  let pw = Float::from_double(attr_float(doc, node, "plane-w", 2.4))
  let ph_attr = attr_float(doc, node, "plane-h", 0.0)
  let ph : Float = if ph_attr > 0.0 { Float::from_double(ph_attr) } else { pw * Float::from_int(sh) / Float::from_int(sw) }

  let rot = split_float_ws(attr_str(doc, node, "rotate"))
  let spin = attr_float(doc, node, "hn-spin", 0.0)
  let spin_x = attr_float(doc, node, "hn-spin-x", 0.0)
  let t_s = anim_ms.to_double() / 1000.0
  let ry = (if rot.length() >= 2 { rot[1] } else { 0.0 }) + t_s * spin
  let rx = (if rot.length() >= 1 { rot[0] } else { 0.0 }) + t_s * spin_x
  let rz = if rot.length() >= 3 { rot[2] } else { 0.0 }
  let model = @scene.mat4_mul(
    @scene.mat4_rotate_y(Float::from_double(ry)),
    @scene.mat4_mul(@scene.mat4_rotate_x(Float::from_double(rx)), @scene.mat4_rotate_z(Float::from_double(rz))),
  )
  // 若指定 position="x y z"，整体平移
  let pos = split_float_ws(attr_str(doc, node, "position"))
  let world_off = if pos.length() >= 3 {
    @scene.mat4_translate(Float::from_double(pos[0]), Float::from_double(pos[1]), Float::from_double(pos[2]))
  } else {
    @scene.mat4_identity()
  }
  let model_final = @scene.mat4_mul(world_off, model)

  let cam_spec = split_float_ws(attr_str(doc, node, "camera"))
  let ex = if cam_spec.length() >= 3 { cam_spec[0] } else { 0.0 }
  let ey = if cam_spec.length() >= 3 { cam_spec[1] } else { 0.0 }
  let ez = if cam_spec.length() >= 3 { cam_spec[2] } else { 3.4 }
  let fov = attr_float(doc, node, "fov", 45.0)
  let cam = @scene.Camera::perspective(
    @scene.vec3(Float::from_double(ex), Float::from_double(ey), Float::from_double(ez)),
    @scene.vec3(0.0, 0.0, 0.0),
    @scene.vec3(0.0, 1.0, 0.0),
    Float::from_double(fov),
    0.1,
    100.0,
  )
  // 静态纹理贴图不发光，保持 HTML 原始配色（unlit textured）。
  let mesh = @scene.Mesh::plane(pw, ph, 1, 1)
  let mat = @render.Material::textured(img, Bilinear)
  let bg_col = paint_bg_color(cs)
  let vp = @render.Viewport::new(b.x, b.y, b.w, b.h)
  let _ = use_cache
  paint_bg(canvas, cs, b, canvas.width, canvas.height)
  paint_border(canvas, cs, b, canvas.width, canvas.height)
  let cscene = @scene.Scene::new(cam)
  cscene.background = if bg_col.a > 0 { bg_col } else { @render.transparent() }
  let _ = cscene.add_node(mesh, mat, model_final)
  let _ = @scene.render_scene(canvas, cscene, vp)

  html3d_panels.push({
    root,
    plane_w: pw,
    plane_h: ph,
    model: model_final,
    eye: cam.eye,
    target: cam.target,
    fov_y: cam.fov_y,
    aspect: Float::from_int(b.w) / Float::from_int(b.h),
    vp_x: Float::from_int(b.x),
    vp_y: Float::from_int(b.y),
    vp_w: Float::from_int(b.w),
    vp_h: Float::from_int(b.h),
    snap_w: sw,
    snap_h: sh,
  })
  let pidx = html3d_panels.length() - 1
  for pid, (lx, ly) in html3d_last_local_pts {
    let (sx, sy) = project_html3d_local(html3d_panels[pidx], lx, ly)
    log_str("html3d: proj #" + pid + " -> " + sx.to_string() + "," + sy.to_string())
  }
  paint_ops.val += 1
}


fn project_html3d_local(p : Html3DPanel, lx : Int, ly : Int) -> (Int, Int) {
  // DOM local pixel -> plane model coords -> world -> clip -> NDC -> screen
  let u = lx.to_double() / p.snap_w.to_double()
  let v = ly.to_double() / p.snap_h.to_double()
  let mx : Float = Float::from_double((u - 0.5) * p.plane_w.to_double())
  let my : Float = Float::from_double((0.5 - v) * p.plane_h.to_double())
  let wp = p.model.transform_point(@scene.vec3(mx, my, 0.0))
  let cam = @scene.Camera::perspective(p.eye, p.target, @scene.vec3(0.0, 1.0, 0.0), p.fov_y, 0.1, 100.0)
  let vp_mat = cam.view_proj(p.aspect)
  let clip = vp_mat.transform_vec4({ x: wp.x, y: wp.y, z: wp.z, w: 1.0 })
  if clip.w.abs() < 0.000001 { return (-1, -1) }
  let nx : Float = clip.x / clip.w
  let ny : Float = clip.y / clip.w
  let sx = p.vp_x + (nx + 1.0) * 0.5 * p.vp_w
  let sy = p.vp_y + (1.0 - ny) * 0.5 * p.vp_h
  (sx.to_int(), sy.to_int())
}

/// 3D 射线求交：屏幕坐标 (px,py) → 世界射线 → 与 HTML 平面相交 → DOM 局部坐标 → HTML 控件命中。
/// 命中返回真实节点 id；未命中返回 -1。
fn hit_test_html3d(doc : @dom.Document, styles : @style.ComputedStyles, px : Int, py : Int) -> Int {
  if html3d_panels.length() == 0 { return -1 }
  let mut i = html3d_panels.length() - 1
  while i >= 0 {
    let p = html3d_panels[i]
    let fx = Float::from_int(px)
    let fy = Float::from_int(py)
    if fx >= p.vp_x && fx < p.vp_x + p.vp_w && fy >= p.vp_y && fy < p.vp_y + p.vp_h {
      // NDC: x in [-1,1] left->right, y in [-1,1] bottom->top
      let ndc_x : Float = (fx - p.vp_x) / p.vp_w * 2.0 - 1.0
      let ndc_y : Float = 1.0 - (fy - p.vp_y) / p.vp_h * 2.0
      // 相机基向量（世界系，look_at 约定）
      let fwd = p.target.sub(p.eye).normalize()
      let right = fwd.cross(@scene.vec3(0.0, 1.0, 0.0)).normalize()
      let upv = right.cross(fwd)
      let fov_rad : Float = p.fov_y * 0.0174532925
      let tan_half = @math.tanf(fov_rad * 0.5)
      let dir_cam_x = ndc_x * tan_half * p.aspect
      let dir_cam_y = ndc_y * tan_half
      let dir_world = right.scale(dir_cam_x).add(upv.scale(dir_cam_y)).add(fwd).normalize()

      // 平面局部坐标系：原点在 model*(0,0,0)，法线为 model*(0,0,1)
      let p0 = p.model.transform_point(@scene.vec3(0.0, 0.0, 0.0))
      let nrm = p.model.transform_dir(@scene.vec3(0.0, 0.0, 1.0)).normalize()
      let denom = nrm.dot(dir_world)
      if denom.abs() > 0.00001 {
        let t : Float = nrm.dot(p0.sub(p.eye)) / denom
        if t > 0.0 {
          let hit_w = p.eye.add(dir_world.scale(t))
          // 求世界坐标下的局部 X/Y 基向量：取 model 作用于 (1,0,0) 与 (0,1,0) 并除以 world 缩放长度。
          let ex_local = p.model.transform_point(@scene.vec3(1.0, 0.0, 0.0)).sub(p0)
          let ey_local = p.model.transform_point(@scene.vec3(0.0, 1.0, 0.0)).sub(p0)
          let len_x = ex_local.length()
          let len_y = ey_local.length()
          if len_x > 0.000001 && len_y > 0.000001 {
            let u_x = ex_local.scale(1.0 / len_x)
            let u_y = ey_local.scale(1.0 / len_y)
            let rel = hit_w.sub(p0)
            let local_x = rel.dot(u_x) // 平面模型空间 x（范围 -pw/2..pw/2，考虑 model 缩放为 1）
            let local_y = rel.dot(u_y) // 模型空间 y（-ph/2..ph/2）
            // 注意：若 model 含非均匀 scale，按 len 比例还原模型单位坐标：
            let scale_x = len_x
            let scale_y = len_y
            let mx = local_x / scale_x
            let my = local_y / scale_y
            if mx >= -p.plane_w * 0.5 && mx <= p.plane_w * 0.5 && my >= -p.plane_h * 0.5 && my <= p.plane_h * 0.5 {
              // 映射到 DOM 快照像素：u = (mx + pw/2)/pw, v = (ph/2 - my)/ph
              let u = (mx + p.plane_w * 0.5) / p.plane_w
              let v = (p.plane_h * 0.5 - my) / p.plane_h
              let lx = Float::from_double(u.to_double() * p.snap_w.to_double()).to_int()
              let ly = Float::from_double(v.to_double() * p.snap_h.to_double()).to_int()
              // 用快照布局（若根未被 canvas drawable 缓存，临时布局一次）
              let hl = match drawable_cache.get(p.root) {
                Some(snap) => snap.layout
                None => compute_html3d_local_layout(doc, p.root, styles, p.snap_w, p.snap_h)
              }
              let h = @layout.hit_test_subtree(doc, hl, p.root, lx, ly, fn(id : Int) -> Bool {
                node_overflow_hidden(styles, id)
              })
              if h >= 0 { return h }
            }
          }
        }
      }
    }
    i -= 1
  }
  -1
}

fn compute_html3d_local_layout(doc : @dom.Document, root : Int, styles : @style.ComputedStyles, tw : Int, th : Int) -> @layout.Layout {
  @layout.layout_subtree(doc, root, tw, th, fn(id : Int) -> @layout.StyleView {
    match styles.get(id) { Some(cs) => to_layout_style(cs, tw, th); None => @layout.StyleView::default() }
  }, measure_text_styled)
}
