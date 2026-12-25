// scene3d_multi.mbt — <hn-scene> 多网格混排（ADR-002 Phase 2）：
// 支持普通几何体（box/sphere/cylinder/plane/obj）与多个 <hn-mesh hn-tex="#id"> HTML 活纹理面板
// 在同一 3D 场景中共享相机与深度缓冲；点击命中使用全场景三角形射线求交（含几何遮挡剔除）。

priv struct MultiMeshEntry {
  node_id : Int
  mesh : @scene.Mesh
  model : @scene.Mat4
  is_html : Bool
  snap_w : Int
  snap_h : Int
}

let scene3d_multi_entries : Ref[Array[MultiMeshEntry]] = { val: [] }

fn is_descendant_or_self(doc : @dom.Document, node : Int, anc : Int) -> Bool {
  let mut cur = node
  while cur >= 0 {
    if cur == anc { return true }
    cur = doc.parent(cur)
  }
  false
}

fn sm_vec_sub(a : (Float, Float, Float), b : (Float, Float, Float)) -> (Float, Float, Float) {
  (a.0 - b.0, a.1 - b.1, a.2 - b.2)
}
fn sm_vec_dot(a : (Float, Float, Float), b : (Float, Float, Float)) -> Float { a.0 * b.0 + a.1 * b.1 + a.2 * b.2 }
fn sm_vec_cross(a : (Float, Float, Float), b : (Float, Float, Float)) -> (Float, Float, Float) {
  (a.1 * b.2 - a.2 * b.1, a.2 * b.0 - a.0 * b.2, a.0 * b.1 - a.1 * b.0)
}

/// Möller–Trumbore：射线原点 ro + t * dir 与三角形 (v0,v1,v2) 求交，返回最小正 t（None 表示无交点）。
fn sm_ray_triangle(
  ro : (Float, Float, Float),
  dir : (Float, Float, Float),
  v0 : (Float, Float, Float),
  v1 : (Float, Float, Float),
  v2 : (Float, Float, Float),
) -> Float? {
  let eps : Float = 0.0000001
  let e1 = sm_vec_sub(v1, v0)
  let e2 = sm_vec_sub(v2, v0)
  let p = sm_vec_cross(dir, e2)
  let det = sm_vec_dot(e1, p)
  if det.abs() < eps { return None }
  let inv : Float = 1.0 / det
  let s = sm_vec_sub(ro, v0)
  let u : Float = sm_vec_dot(s, p) * inv
  if u < 0.0 || u > 1.0 { return None }
  let q = sm_vec_cross(s, e1)
  let v : Float = sm_vec_dot(dir, q) * inv
  if v < 0.0 || u + v > 1.0 { return None }
  let t : Float = sm_vec_dot(e2, q) * inv
  if t > 0.0001 { Some(t) } else { None }
}

fn mesh_world_min_t(mesh : @scene.Mesh, model : @scene.Mat4, ro : @scene.Vec3, dir : @scene.Vec3) -> Float? {
  let mut best : Float = 1.0e9
  let mut hit = false
  let n = mesh.indices.length()
  let mut i = 0
  while i + 2 < n {
    let i0 = mesh.indices[i] * 3
    let i1 = mesh.indices[i + 1] * 3
    let i2 = mesh.indices[i + 2] * 3
    if i0 + 2 < mesh.positions.length() && i1 + 2 < mesh.positions.length() && i2 + 2 < mesh.positions.length() {
      let p0 = model.transform_point(@scene.vec3(mesh.positions[i0], mesh.positions[i0 + 1], mesh.positions[i0 + 2]))
      let p1 = model.transform_point(@scene.vec3(mesh.positions[i1], mesh.positions[i1 + 1], mesh.positions[i1 + 2]))
      let p2 = model.transform_point(@scene.vec3(mesh.positions[i2], mesh.positions[i2 + 1], mesh.positions[i2 + 2]))
      let t_opt = sm_ray_triangle(
        (ro.x, ro.y, ro.z),
        (dir.x, dir.y, dir.z),
        (p0.x, p0.y, p0.z),
        (p1.x, p1.y, p1.z),
        (p2.x, p2.y, p2.z),
      )
      match t_opt {
        Some(t) => if t < best { best = t; hit = true }
        None => ()
      }
    }
    i += 3
  }
  if hit { Some(best) } else { None }
}

fn mesh_hit_uv(mesh : @scene.Mesh, model : @scene.Mat4, ro : @scene.Vec3, dir : @scene.Vec3) -> (Float, Float)? {
  let mut best : Float = 1.0e9
  let mut bu : Float = -1.0
  let mut bv : Float = -1.0
  let n = mesh.indices.length()
  let mut i = 0
  while i + 2 < n {
    let ia = mesh.indices[i]
    let ib = mesh.indices[i + 1]
    let ic = mesh.indices[i + 2]
    let i0 = ia * 3; let i1 = ib * 3; let i2 = ic * 3
    let u0 = ia * 2; let u1 = ib * 2; let u2 = ic * 2
    if i2 + 2 < mesh.positions.length() && u2 + 1 < mesh.uvs.length() {
      let p0 = model.transform_point(@scene.vec3(mesh.positions[i0], mesh.positions[i0 + 1], mesh.positions[i0 + 2]))
      let p1 = model.transform_point(@scene.vec3(mesh.positions[i1], mesh.positions[i1 + 1], mesh.positions[i1 + 2]))
      let p2 = model.transform_point(@scene.vec3(mesh.positions[i2], mesh.positions[i2 + 1], mesh.positions[i2 + 2]))
      let v0 = (p0.x, p0.y, p0.z); let v1 = (p1.x, p1.y, p1.z); let v2 = (p2.x, p2.y, p2.z)
      let e1 = sm_vec_sub(v1, v0)
      let e2 = sm_vec_sub(v2, v0)
      let p = sm_vec_cross((dir.x, dir.y, dir.z), e2)
      let det = sm_vec_dot(e1, p)
      if det.abs() >= 0.0000001 {
        let inv : Float = 1.0 / det
        let s = sm_vec_sub((ro.x, ro.y, ro.z), v0)
        let u : Float = sm_vec_dot(s, p) * inv
        let q = sm_vec_cross(s, e1)
        let v : Float = sm_vec_dot((dir.x, dir.y, dir.z), q) * inv
        let t : Float = sm_vec_dot(e2, q) * inv
        if u >= -0.0001 && v >= -0.0001 && u + v <= 1.0001 && t > 0.0001 && t < best {
          best = t
          let w0 : Float = 1.0 - u - v
          bu = mesh.uvs[u0] * w0 + mesh.uvs[u1] * u + mesh.uvs[u2] * v
          bv = mesh.uvs[u0 + 1] * w0 + mesh.uvs[u1 + 1] * u + mesh.uvs[u2 + 1] * v
        }
      }
    }
    i += 3
  }
  if bu >= 0.0 { Some((bu, bv)) } else { None }
}

fn load_mesh_geom(doc : @dom.Document, node : Int, def_geo : String, cache_map : Map[String, @scene.Mesh]) -> @scene.Mesh? {
  let src = attr_str(doc, node, "src")
  if src != "" && src.to_lower().ends_with(".obj") {
    match cache_map.get("obj:" + src) {
      Some(m) => return Some(m)
      None => {
        match load_asset(src) {
          Some(b) => {
            let m = @scene.Mesh::from_obj(@utf8.decode_lossy(b))
            cache_map.set("obj:" + src, m)
            return Some(m)
          }
          None => return None
        }
      }
    }
  }
  let geo = match doc.get_attr(node, "geo") {
    Some(g) => if g != "" { g } else { def_geo }
    None => def_geo
  }
  match cache_map.get("geo:" + geo) {
    Some(m) => Some(m)
    None => {
      let m = match geo {
        "sphere" => @scene.Mesh::sphere(1.0, 28, 18)
        "cylinder" => @scene.Mesh::cylinder(0.8, 2.0, 28)
        "plane" => @scene.Mesh::plane(2.0, 2.0, 1, 1)
        _ => @scene.Mesh::box(1.6, 1.6, 1.6)
      }
      cache_map.set("geo:" + geo, m)
      Some(m)
    }
  }
}

fn has_multiple_or_tex_meshes(doc : @dom.Document, scene_node : Int) -> Bool {
  let mut n = 0
  for k in doc.element_children(scene_node) {
    if doc.tag(k) == "hn-mesh" {
      n += 1
      if attr_str(doc, k, "hn-tex") != "" { return true }
    }
  }
  n >= 2
}

/// 渲染多网格场景（普通几何 + 多个 HTML 活纹理平面共享深度缓冲），并保存射线命中表。
fn paint_scene_multi(
  doc : @dom.Document,
  scene_node : Int,
  b : @layout.Box,
  cs : @style.ComputedStyle,
  styles : @style.ComputedStyles,
  canvas : @render.Canvas,
  images : Map[String, @render.Image],
  anim_ms : Int64,
) -> Unit {
  let bg_attr = attr_str(doc, scene_node, "background")
  let bg = if bg_attr != "" {
    match @css.parse_color_from_string(bg_attr) { Some(c) => paint_color(c); None => @render.hex(0x0B1024) }
  } else {
    let c = paint_bg_color(cs)
    if c.a > 0 { c } else { @render.hex(0x0B1024) }
  }
  // 相机与场景灯光
  let mut cam_eye = split_float_ws(attr_str(doc, scene_node, "camera"))
  let mut cam_target = split_float_ws(attr_str(doc, scene_node, "target"))
  let mut fov = attr_float(doc, scene_node, "fov", 45.0)
  let lights : Array[(Double, Double, Double, Double)] = []
  let mut ambient : Double? = None
  for k in doc.element_children(scene_node) {
    let tag = doc.tag(k)
    if tag == "hn-camera" {
      let p = split_float_ws(attr_str(doc, k, "pos"))
      if p.length() >= 3 { cam_eye = p }
      let t = split_float_ws(attr_str(doc, k, "target"))
      if t.length() >= 3 { cam_target = t }
      let f = attr_float(doc, k, "fov", 0.0)
      if f > 0.0 { fov = f }
    } else if tag == "hn-light" {
      let ty = attr_str(doc, k, "type")
      let inten = attr_float(doc, k, "intensity", 1.0)
      if ty == "ambient" {
        ambient = Some(inten)
      } else {
        let d = split_float_ws(attr_str(doc, k, "dir"))
        if d.length() >= 3 { lights.push((d[0], d[1], d[2], inten)) }
      }
    }
  }
  let ex = if cam_eye.length() >= 3 { cam_eye[0] } else { 0.0 }
  let ey = if cam_eye.length() >= 3 { cam_eye[1] } else { 0.0 }
  let ez = if cam_eye.length() >= 3 { cam_eye[2] } else { 4.2 }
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
  let cscene = @scene.Scene::new(cam)
  cscene.background = bg
  if lights.length() > 0 {
    cscene.clear_lights()
    let a = match ambient { Some(v) => v; None => 0.35 }
    cscene.set_ambient(Float::from_double(a), Float::from_double(a), Float::from_double(a))
    for l in lights {
      cscene.add_dir_light(Float::from_double(l.0), Float::from_double(l.1), Float::from_double(l.2), Float::from_double(l.3), Float::from_double(l.3), Float::from_double(l.3))
    }
  } else {
    match ambient { Some(a) => cscene.set_ambient(Float::from_double(a), Float::from_double(a), Float::from_double(a)); None => () }
  }

  paint_bg(canvas, cs, b, canvas.width, canvas.height)
  paint_border(canvas, cs, b, canvas.width, canvas.height)

  let geo_cache : Map[String, @scene.Mesh] = Map([])
  let entries : Array[MultiMeshEntry] = []
  let scene_spin = attr_float(doc, scene_node, "hn-spin", 0.0)
  let scene_t = anim_ms.to_double() / 1000.0
  let scene_rot_m = @scene.mat4_rotate_y(Float::from_double(scene_t * scene_spin))

  for k in doc.element_children(scene_node) {
    if doc.tag(k) != "hn-mesh" { continue }
    let mrot = split_float_ws(attr_str(doc, k, "rotate"))
    let mspin = attr_float(doc, k, "hn-spin", 0.0)
    let mspin_x = attr_float(doc, k, "hn-spin-x", 0.0)
    let ry = (if mrot.length() >= 2 { mrot[1] } else { 0.0 }) + scene_t * mspin
    let rx = (if mrot.length() >= 1 { mrot[0] } else { 0.0 }) + scene_t * mspin_x
    let rz = if mrot.length() >= 3 { mrot[2] } else { 0.0 }
    let rmat = @scene.mat4_mul(@scene.mat4_rotate_y(Float::from_double(ry)), @scene.mat4_mul(@scene.mat4_rotate_x(Float::from_double(rx)), @scene.mat4_rotate_z(Float::from_double(rz))))
    let pos = split_float_ws(attr_str(doc, k, "position"))
    let pmat = if pos.length() >= 3 {
      @scene.mat4_translate(Float::from_double(pos[0]), Float::from_double(pos[1]), Float::from_double(pos[2]))
    } else { @scene.mat4_identity() }
    let model = @scene.mat4_mul(scene_rot_m, @scene.mat4_mul(pmat, rmat))
    let tex_ref = attr_str(doc, k, "hn-tex")
    if tex_ref != "" {
      let root = find_node_by_ref(doc, tex_ref)
      if root >= 0 {
        let mut tw = attr_int(doc, k, "tex-width", 360)
        let mut th = attr_int(doc, k, "tex-height", 220)
        tw = tw.min(2048).max(32)
        th = th.min(2048).max(32)
        let (img, sw, sh) = html_tex_image_for(doc, root, styles, images, anim_ms, tw, th)
        let pw = Float::from_double(attr_float(doc, k, "plane-w", 2.4))
        let ph_a = attr_float(doc, k, "plane-h", 0.0)
        let ph = if ph_a > 0.0 { Float::from_double(ph_a) } else { pw * Float::from_int(sh) / Float::from_int(sw) }
        let mesh = @scene.Mesh::plane(pw, ph, 1, 1)
        let mat = @render.Material::textured(img, Bilinear)
        let _ = cscene.add_node(mesh, mat, model)
        entries.push({ node_id: k, mesh, model, is_html: true, snap_w: sw, snap_h: sh })
        // 正反变换自检：打印带 hn-probe 子元素在该 HTML 网格上的 3D 投影屏幕坐标（含本 mesh model）
        for did in doc.elements() {
          if doc.has_attr(did, "hn-probe") && doc.is_attached(did) && is_descendant_or_self(doc, did, root) {
            match compute_html3d_local_layout(doc, root, styles, sw, sh).boxes.get(did) {
              Some(db) => {
                let lcx = db.x + db.w / 2
                let lcy = db.y + db.h / 2
                let u : Float = Float::from_int(lcx) / Float::from_int(sw)
                let v : Float = Float::from_int(lcy) / Float::from_int(sh)
                let mx : Float = (u - 0.5) * pw
                let my : Float = (0.5 - v) * ph
                let wp = model.transform_point(@scene.vec3(mx, my, 0.0))
                let clip = cam.view_proj(Float::from_int(b.w) / Float::from_int(b.h)).transform_vec4({ x: wp.x, y: wp.y, z: wp.z, w: 1.0 })
                if clip.w.abs() > 0.000001 {
                  let sx = Float::from_int(b.x) + (clip.x / clip.w + 1.0) * 0.5 * Float::from_int(b.w)
                  let sy = Float::from_int(b.y) + (1.0 - clip.y / clip.w) * 0.5 * Float::from_int(b.h)
                  let pline = "multi3d: proj #" + attr_str(doc, did, "id") + " -> " + sx.to_int().to_string() + "," + sy.to_int().to_string()
                  if !multi_proj_last.contains(pline) || multi_proj_last.length() < 16 {
                    if !multi_proj_last.contains(pline) {
                      multi_proj_last.push(pline)
                      if multi_proj_last.length() > 64 { let _ = multi_proj_last.remove(0) }
                      log_str(pline)
                    }
                  }
                }
              }
              None => ()
            }
          }
        }
      }
    } else {
      match load_mesh_geom(doc, k, "box", geo_cache) {
        Some(mesh) => {
          let mcol_str = attr_str(doc, k, "color")
          let mcol = match @css.parse_color_from_string(mcol_str) { Some(c) => paint_color(c); None => @render.rgba(127, 208, 192, 255) }
          let mat = @render.Material::new(mcol)
          if doc.has_attr(k, "wireframe") { cscene.wireframe = true }
          let _ = cscene.add_node(mesh, mat, model)
          entries.push({ node_id: k, mesh, model, is_html: false, snap_w: 0, snap_h: 0 })
        }
        None => ()
      }
    }
  }
  let vp = @render.Viewport::new(b.x, b.y, b.w, b.h)
  let _ = @scene.render_scene(canvas, cscene, vp)
  scene3d_multi_entries.val = entries
  scene3d_multi_meta.val = Some((b.x, b.y, b.w, b.h, cam.eye, cam.target, cam.fov_y))
  paint_ops.val += entries.length()
}

let multi_proj_last : Array[String] = []

let scene3d_multi_meta : Ref[(Int, Int, Int, Int, @scene.Vec3, @scene.Vec3, Float)?] = { val: None }

fn scene3d_multi_clear() -> Unit {
  scene3d_multi_entries.val = []
  scene3d_multi_meta.val = None
}

/// 多网格场景全场景射线求交命中：遍历所有场景网格找最近三角形交点 t；若最近命中属于 HTML 面板，
/// 用其插值 UV 映射到 DOM 坐标并返回真实元素节点 id；被几何体遮挡时返回 -1（不穿透点击）。
fn hit_test_scene3d_multi(doc : @dom.Document, styles : @style.ComputedStyles, px : Int, py : Int) -> Int {
  let (bx, by, bw, bh, eye, target, fov_y) = match scene3d_multi_meta.val {
    Some(m) => m
    None => return -1
  }
  if scene3d_multi_entries.val.length() == 0 { return -1 }
  let fx = Float::from_int(px); let fy = Float::from_int(py)
  if fx < Float::from_int(bx) || fx >= Float::from_int(bx + bw) || fy < Float::from_int(by) || fy >= Float::from_int(by + bh) {
    return -1
  }
  let ndc_x : Float = (fx - Float::from_int(bx)) / Float::from_int(bw) * 2.0 - 1.0
  let ndc_y : Float = 1.0 - (fy - Float::from_int(by)) / Float::from_int(bh) * 2.0
  let aspect : Float = Float::from_int(bw) / Float::from_int(bh)
  let fwd = target.sub(eye).normalize()
  let right = fwd.cross(@scene.vec3(0.0, 1.0, 0.0)).normalize()
  let upv = right.cross(fwd)
  let fov_rad : Float = fov_y * 0.0174532925
  let tan_half = @math.tanf(fov_rad * 0.5)
  let dir_world = right.scale(ndc_x * tan_half * aspect).add(upv.scale(ndc_y * tan_half)).add(fwd).normalize()

  // 先找全局最近交点 t（含非 HTML 几何体遮挡），再检查该最近项是否为 HTML。
  let mut best_t : Float = 1.0e9
  let mut best_idx = -1
  let entries = scene3d_multi_entries.val
  for idx, e in entries {
    match mesh_world_min_t(e.mesh, e.model, eye, dir_world) {
      Some(t) => if t < best_t { best_t = t; best_idx = idx }
      None => ()
    }
  }
  if best_idx < 0 { return -1 }
  let e = entries[best_idx]
  if !e.is_html { return -1 }
  // 在命中的 HTML 网格上计算 UV
  match mesh_hit_uv(e.mesh, e.model, eye, dir_world) {
    Some((u, v)) => {
      let lx = Float::from_double(u.to_double() * e.snap_w.to_double()).to_int()
      let ly = Float::from_double(v.to_double() * e.snap_h.to_double()).to_int()
      // 找到该 mesh 对应的源 DOM 根（html-tex 的 root）：
      // 从 MultiMeshEntry.node_id 取 hn-tex 属性：
      let owner_node = e.node_id
      let root = find_node_by_ref(doc, attr_str(doc, owner_node, "hn-tex"))
      if root < 0 { return -1 }
      let hl = compute_html3d_local_layout(doc, root, styles, e.snap_w, e.snap_h)
      let h = @layout.hit_test_subtree(doc, hl, root, lx, ly, fn(id : Int) -> Bool { node_overflow_hidden(styles, id) })
      if h >= 0 { return h }
    }
    None => ()
  }
  -1
}
