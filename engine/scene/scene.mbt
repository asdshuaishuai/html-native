// hn/engine/scene — 场景图 + 软光栅场景渲染（顶点变换 / 近平面裁剪 / 光照 / 深度 / 线框）。
//
// 场景 = 节点列表（局部变换 + 可选父节点，形成层级）+ 相机 + 光照 + 背景 + 光栅选项。
// 渲染：`render_scene(canvas, scene, viewport)`；只影响 viewport 区域（内部 push_clip），
// 背景 alpha>0 时先用背景色清该区域（alpha=0 则保留画布已有像素，便于与 2D/其它图层合成）。

/// 场景节点。`transform` 为局部变换；`parent` 为父节点索引（-1 表示根）。
pub(all) struct SceneNode {
  mesh : Mesh
  material : @render.Material
  mut transform : Mat4
  mut parent : Int
  mut visible : Bool
}

/// 场景：节点 + 相机 + 光照 + 背景 + 光栅/线框选项。
pub(all) struct Scene {
  nodes : Array[SceneNode]
  mut camera : Camera
  mut lighting : @render.Lighting
  mut background : @render.Color
  mut cull : Bool
  mut wireframe : Bool
  mut wire_color : @render.Color
}

/// 新建场景（默认相机、默认三点式工作室光、透明背景、背面剔除关闭）。
pub fn Scene::new(camera : Camera) -> Scene {
  {
    nodes: [],
    camera,
    lighting: @render.Lighting::default_studio(),
    background: @render.transparent(),
    cull: false,
    wireframe: false,
    wire_color: @render.rgba(150, 205, 255, 120),
  }
}

/// 添加根节点（返回节点索引，可用于后续作为父节点）。
pub fn Scene::add_node(
  self : Scene,
  mesh : Mesh,
  material : @render.Material,
  transform : Mat4,
) -> Int {
  let idx = self.nodes.length()
  self.nodes.push({
    mesh,
    material,
    transform,
    parent: -1,
    visible: true,
  })
  idx
}

/// 以已有节点为父添加子节点（层级变换：world = parent.world * local）。
/// `parent` 必须 < 当前节点数（先加父后加子）。
pub fn Scene::add_child_node(
  self : Scene,
  parent : Int,
  mesh : Mesh,
  material : @render.Material,
  transform : Mat4,
) -> Int {
  let idx = self.nodes.length()
  self.nodes.push({
    mesh,
    material,
    transform,
    parent,
    visible: true,
  })
  idx
}

/// 更新节点局部变换。
pub fn Scene::set_node_transform(self : Scene, index : Int, transform : Mat4) -> Unit {
  if index >= 0 && index < self.nodes.length() {
    self.nodes[index].transform = transform
  }
}

/// 恢复默认三点式工作室光（环境光 + 主光 + 冷色补光）。
pub fn Scene::use_studio_light(self : Scene) -> Unit {
  self.lighting = @render.Lighting::default_studio()
}

/// 清空所有光源（环境光归零、方向光清空）。
pub fn Scene::clear_lights(self : Scene) -> Unit {
  self.lighting = @render.Lighting::new(0.0, 0.0, 0.0)
}

/// 设置环境光强度（线性 0..1+，保留现有方向光）。
pub fn Scene::set_ambient(self : Scene, r : Float, g : Float, b : Float) -> Unit {
  let old = self.lighting
  self.lighting = {
    ar: r,
    ag: g,
    ab: b,
    dirs: old.dirs,
  }
}

/// 追加一个方向光（方向为指向光源的方向，自动归一化；r/g/b 为强度×颜色）。
pub fn Scene::add_dir_light(
  self : Scene,
  dx : Float,
  dy : Float,
  dz : Float,
  r : Float,
  g : Float,
  b : Float,
) -> Unit {
  let old = self.lighting
  let n = old.dirs.length()
  let empty : FixedArray[@render.DirLight] = []
  let nd : FixedArray[@render.DirLight] = FixedArray::make(n + 1, @render.DirLight::new(0.0, 1.0, 0.0, 1.0, 1.0, 1.0))
  let mut i = 0
  while i < n {
    nd[i] = old.dirs[i]
    i += 1
  }
  nd[n] = @render.DirLight::new(dx, dy, dz, r, g, b)
  let _ = empty
  self.lighting = {
    ar: old.ar,
    ag: old.ag,
    ab: old.ab,
    dirs: nd,
  }
}

/// 一次场景渲染的统计（三角形/像素计数，供基准与诊断）。
pub(all) struct RenderStats {
  tris_submitted : Int
  tris_culled : Int
  tris_rasterized : Int
  pixels_shaded : Int
  pixels_covered : Int
  pixels_blended : Int
}

/// 内部：近平面裁剪用的顶点（世界/法线/UV/视空间坐标）。
priv struct ViewVert {
  wx : Float
  wy : Float
  wz : Float
  nx : Float
  ny : Float
  nz : Float
  u : Float
  v : Float
  vx : Float
  vy : Float
  vz : Float
}

/// 内部：两点线性插值（近平面裁剪用）。
fn lerp_view_vert(a : ViewVert, b : ViewVert, t : Float) -> ViewVert {
  let it : Float = 1.0 - t
  {
    wx: a.wx * it + b.wx * t,
    wy: a.wy * it + b.wy * t,
    wz: a.wz * it + b.wz * t,
    nx: a.nx * it + b.nx * t,
    ny: a.ny * it + b.ny * t,
    nz: a.nz * it + b.nz * t,
    u: a.u * it + b.u * t,
    v: a.v * it + b.v * t,
    vx: a.vx * it + b.vx * t,
    vy: a.vy * it + b.vy * t,
    vz: a.vz * it + b.vz * t,
  }
}

/// 内部：把视空间顶点投影为 RasterVertex（屏幕坐标相对视口）。
fn project_view_vert(
  proj : Mat4,
  vp_w : Float,
  vp_h : Float,
  v : ViewVert,
) -> @render.RasterVertex {
  let c = proj.transform_vec4({ x: v.vx, y: v.vy, z: v.vz, w: 1.0 })
  let inv_w : Float = if c.w.abs() > 0.0000001 { 1.0 / c.w } else { 1.0 }
  let ndc_x = c.x * inv_w
  let ndc_y = c.y * inv_w
  let ndc_z = c.z * inv_w
  let rv = @render.RasterVertex::new()
  rv.x = (ndc_x * 0.5 + 0.5) * vp_w
  rv.y = ((1.0 : Float) - ndc_y * 0.5 - 0.5) * vp_h
  rv.z = ndc_z
  rv.inv_w = inv_w
  rv.u = v.u
  rv.v = v.v
  rv.nx = v.nx
  rv.ny = v.ny
  rv.nz = v.nz
  rv.wx = v.wx
  rv.wy = v.wy
  rv.wz = v.wz
  rv
}

/// 内部：视空间三角形近平面裁剪后投影光栅化。`near` 为近平面距离（view z = -near）。
fn raster_view_triangle(
  rz : @render.Rasterizer,
  proj : Mat4,
  vp : @render.Viewport,
  a : ViewVert,
  b : ViewVert,
  c : ViewVert,
  near : Float,
  mat : @render.Material,
) -> Unit {
  let vpw = Float::from_int(vp.w)
  let vph = Float::from_int(vp.h)
  let da : Float = -a.vz - near
  let db : Float = -b.vz - near
  let dc : Float = -c.vz - near
  if da >= 0.0 && db >= 0.0 && dc >= 0.0 {
    let ra = project_view_vert(proj, vpw, vph, a)
    let rb = project_view_vert(proj, vpw, vph, b)
    let rc = project_view_vert(proj, vpw, vph, c)
    let _ = rz.draw_triangle(ra, rb, rc, mat)
    return
  }
  if da < 0.0 && db < 0.0 && dc < 0.0 {
    rz.tris_submitted += 1
    rz.tris_culled += 1
    return
  }
  // Sutherland-Hodgman：对平面 -z_view >= near 裁剪，保留 da >= 0 的一侧
  let poly : Array[ViewVert] = []
  let vs : Array[ViewVert] = [a, b, c]
  let ds : Array[Float] = [da, db, dc]
  let mut i = 0
  while i < 3 {
    let j = (i + 1) % 3
    let v0 = vs[i]
    let v1 = vs[j]
    let d0 = ds[i]
    let d1 = ds[j]
    if d0 >= 0.0 {
      poly.push(v0)
    }
    if (d0 >= 0.0) != (d1 >= 0.0) {
      let denom : Float = d0 - d1
      let t : Float = if denom.abs() > 0.0000001 { d0 / denom } else { 0.0 }
      poly.push(lerp_view_vert(v0, v1, t))
    }
    i += 1
  }
  let np = poly.length()
  if np < 3 {
    rz.tris_submitted += 1
    rz.tris_culled += 1
    return
  }
  let r0 = project_view_vert(proj, vpw, vph, poly[0])
  let mut k = 1
  while k + 1 < np {
    // 裁剪后三角扇：每个子三角单独提交统计
    let r1 = project_view_vert(proj, vpw, vph, poly[k])
    let r2 = project_view_vert(proj, vpw, vph, poly[k + 1])
    let _ = rz.draw_triangle(r0, r1, r2, mat)
    k += 1
  }
}

/// 渲染场景到 `vp` 区域。只修改画布上该区域（遵守并设置 clip）；返回统计。
pub fn render_scene(canvas : @render.Canvas, scene : Scene, vp : @render.Viewport) -> RenderStats {
  let empty = {
    tris_submitted: 0,
    tris_culled: 0,
    tris_rasterized: 0,
    pixels_shaded: 0,
    pixels_covered: 0,
    pixels_blended: 0,
  }
  if vp.w <= 0 || vp.h <= 0 || canvas.width <= 0 || canvas.height <= 0 {
    return empty
  }
  let cam = scene.camera
  let aspect : Float = Float::from_int(vp.w) / Float::from_int(vp.h)
  let view = cam.view()
  let proj = cam.projection(aspect)
  let near = cam.near
  if scene.background.a > 0 {
    canvas.clear_rect(vp.x, vp.y, vp.w, vp.h, scene.background)
  }
  canvas.push_clip(vp.x, vp.y, vp.w, vp.h)
  let rz = @render.Rasterizer::new(canvas, vp)
  rz.eye_x = cam.eye.x
  rz.eye_y = cam.eye.y
  rz.eye_z = cam.eye.z
  rz.lighting = scene.lighting
  rz.cull = scene.cull
  rz.wireframe = scene.wireframe
  rz.wire_color = scene.wire_color
  // 节点世界矩阵（层级：先父后子；子节点索引 > 父节点索引）
  let nn = scene.nodes.length()
  let worlds : Array[Mat4] = []
  let visibles : Array[Bool] = []
  let mut ni = 0
  while ni < nn {
    let node = scene.nodes[ni]
    let world = if node.parent >= 0 && node.parent < ni {
      mat4_mul(worlds[node.parent], node.transform)
    } else {
      node.transform
    }
    let vis = node.visible && (if node.parent >= 0 && node.parent < ni {
      visibles[node.parent]
    } else {
      true
    })
    worlds.push(world)
    visibles.push(vis)
    if vis {
      let model = world
      let nm = model.normal_matrix()
      let mesh = node.mesh
      let nv = mesh.vertex_count()
      // 逐顶点：世界位置 / 世界法线（归一化）/ 视空间位置
      let vpos : FixedArray[Float] = FixedArray::make(nv * 3, 0.0)
      let vnrm : FixedArray[Float] = FixedArray::make(nv * 3, 0.0)
      let vview : FixedArray[Float] = FixedArray::make(nv * 3, 0.0)
      let mut i = 0
      while i < nv {
        let p = model.transform_point({
          x: mesh.positions[i * 3],
          y: mesh.positions[i * 3 + 1],
          z: mesh.positions[i * 3 + 2],
        })
        let q = view.transform_point(p)
        vpos[i * 3] = p.x
        vpos[i * 3 + 1] = p.y
        vpos[i * 3 + 2] = p.z
        vview[i * 3] = q.x
        vview[i * 3 + 1] = q.y
        vview[i * 3 + 2] = q.z
        let n = nm.transform_dir({
          x: mesh.normals[i * 3],
          y: mesh.normals[i * 3 + 1],
          z: mesh.normals[i * 3 + 2],
        }).normalize()
        vnrm[i * 3] = n.x
        vnrm[i * 3 + 1] = n.y
        vnrm[i * 3 + 2] = n.z
        i += 1
      }
      let idx = mesh.indices
      let nt = idx.length() / 3
      let has_uv = mesh.uvs.length() >= nv * 2
      let mut t = 0
      while t < nt {
        let ia = idx[t * 3]
        let ib = idx[t * 3 + 1]
        let ic = idx[t * 3 + 2]
        let va = {
          wx: vpos[ia * 3],
          wy: vpos[ia * 3 + 1],
          wz: vpos[ia * 3 + 2],
          nx: vnrm[ia * 3],
          ny: vnrm[ia * 3 + 1],
          nz: vnrm[ia * 3 + 2],
          u: if has_uv { mesh.uvs[ia * 2] } else { 0.0 },
          v: if has_uv { mesh.uvs[ia * 2 + 1] } else { 0.0 },
          vx: vview[ia * 3],
          vy: vview[ia * 3 + 1],
          vz: vview[ia * 3 + 2],
        }
        let vb = {
          wx: vpos[ib * 3],
          wy: vpos[ib * 3 + 1],
          wz: vpos[ib * 3 + 2],
          nx: vnrm[ib * 3],
          ny: vnrm[ib * 3 + 1],
          nz: vnrm[ib * 3 + 2],
          u: if has_uv { mesh.uvs[ib * 2] } else { 0.0 },
          v: if has_uv { mesh.uvs[ib * 2 + 1] } else { 0.0 },
          vx: vview[ib * 3],
          vy: vview[ib * 3 + 1],
          vz: vview[ib * 3 + 2],
        }
        let vc = {
          wx: vpos[ic * 3],
          wy: vpos[ic * 3 + 1],
          wz: vpos[ic * 3 + 2],
          nx: vnrm[ic * 3],
          ny: vnrm[ic * 3 + 1],
          nz: vnrm[ic * 3 + 2],
          u: if has_uv { mesh.uvs[ic * 2] } else { 0.0 },
          v: if has_uv { mesh.uvs[ic * 2 + 1] } else { 0.0 },
          vx: vview[ic * 3],
          vy: vview[ic * 3 + 1],
          vz: vview[ic * 3 + 2],
        }
        raster_view_triangle(rz, proj, vp, va, vb, vc, near, node.material)
        t += 1
      }
    }
    ni += 1
  }
  let stats = {
    tris_submitted: rz.tris_submitted,
    tris_culled: rz.tris_culled,
    tris_rasterized: rz.tris_rasterized,
    pixels_shaded: rz.pixels_shaded,
    pixels_covered: rz.pixels_covered,
    pixels_blended: rz.pixels_blended,
  }
  canvas.pop_clip()
  stats
}
