// hn/engine/scene — 网格（顶点/法线/UV/索引）与内置几何。
//
// 约定：
// - 面片（plane）位于 XY 平面、法线 +Z，正面为从 +Z 看的逆时针（CCW）；UV 原点左上
//   （u 向右、v 向下），因此图片按正常方向贴在平面上（+Y 是图片顶部）。
// - 盒子/球/圆柱：正面 CCW 朝外；UV 同样 u 向右、v 向下。
// - 顶点数据用 `FixedArray[Float]` 交错（xyz / uv 各 3/2 个 Float 每顶点）；索引为三角形列表。
// - 网格生成后可直接改 `positions`（如波浪动画）；法线可由 `recompute_normals` 重算。

/// 三角网格。`positions` 长度 = 3 * vertex_count；`uvs` 长度 = 2 * vertex_count。
pub(all) struct Mesh {
  positions : FixedArray[Float]
  normals : FixedArray[Float]
  uvs : FixedArray[Float]
  indices : FixedArray[Int]
}

/// 从动态数组构造网格。
pub fn Mesh::from_arrays(
  positions : Array[Float],
  normals : Array[Float],
  uvs : Array[Float],
  indices : Array[Int],
) -> Mesh {
  {
    positions: FixedArray::from_array(positions),
    normals: FixedArray::from_array(normals),
    uvs: FixedArray::from_array(uvs),
    indices: FixedArray::from_array(indices),
  }
}

/// 顶点数。
pub fn Mesh::vertex_count(self : Mesh) -> Int {
  self.positions.length() / 3
}

/// 三角形数。
pub fn Mesh::triangle_count(self : Mesh) -> Int {
  self.indices.length() / 3
}

/// 内部：网格构建器。
priv struct MeshBuilder {
  pos : Array[Float]
  nrm : Array[Float]
  uv : Array[Float]
  idx : Array[Int]
}

fn MeshBuilder::new() -> MeshBuilder {
  { pos: [], nrm: [], uv: [], idx: [] }
}

fn MeshBuilder::vertex(
  self : MeshBuilder,
  x : Float,
  y : Float,
  z : Float,
  nx : Float,
  ny : Float,
  nz : Float,
  u : Float,
  v : Float,
) -> Int {
  let i = self.pos.length() / 3
  self.pos.push(x)
  self.pos.push(y)
  self.pos.push(z)
  self.nrm.push(nx)
  self.nrm.push(ny)
  self.nrm.push(nz)
  self.uv.push(u)
  self.uv.push(v)
  i
}

fn MeshBuilder::tri(self : MeshBuilder, a : Int, b : Int, c : Int) -> Unit {
  self.idx.push(a)
  self.idx.push(b)
  self.idx.push(c)
}

fn MeshBuilder::quad(self : MeshBuilder, a : Int, b : Int, c : Int, d : Int) -> Unit {
  self.tri(a, b, c)
  self.tri(a, c, d)
}

fn MeshBuilder::build(self : MeshBuilder) -> Mesh {
  Mesh::from_arrays(self.pos, self.nrm, self.uv, self.idx)
}

/// 平面网格（XY 平面，法线 +Z；细分 seg_x × seg_y；正面 CCW）。
/// UV：u 从左到右 0..1，v 从上到下 0..1（图片顶部在 +Y）。
pub fn Mesh::plane(width : Float, height : Float, seg_x : Int, seg_y : Int) -> Mesh {
  let sx = if seg_x < 1 { 1 } else { seg_x }
  let sy = if seg_y < 1 { 1 } else { seg_y }
  let b = MeshBuilder::new()
  let hw = width * 0.5
  let hh = height * 0.5
  let mut j = 0
  while j <= sy {
    let fy : Float = Float::from_int(j) / Float::from_int(sy)
    let mut i = 0
    while i <= sx {
      let fx : Float = Float::from_int(i) / Float::from_int(sx)
      // 从顶部 (j=0 → y=+hh) 到底部
      let _ = b.vertex(
        -hw + width * fx,
        hh - height * fy,
        0.0,
        0.0,
        0.0,
        1.0,
        fx,
        fy,
      )
      i += 1
    }
    j += 1
  }
  let cols = sx + 1
  j = 0
  while j < sy {
    let mut i = 0
    while i < sx {
      let tl = j * cols + i
      let tr = j * cols + i + 1
      let bl = (j + 1) * cols + i
      let br = (j + 1) * cols + i + 1
      // 从 +Z 看：bl → br → tr 为逆时针
      b.tri(bl, br, tr)
      b.tri(bl, tr, tl)
      i += 1
    }
    j += 1
  }
  b.build()
}

/// 盒子网格（中心在原点，尺寸 sx × sy × sz；6 面各 4 顶点，UV 0..1）。
/// 面顺序：0 +Z(前), 1 -Z(后), 2 +X(右), 3 -X(左), 4 +Y(上), 5 -Y(下)。
pub fn Mesh::box(sx : Float, sy : Float, sz : Float) -> Mesh {
  let b = MeshBuilder::new()
  let hx = sx * 0.5
  let hy = sy * 0.5
  let hz = sz * 0.5
  // +Z front
  let a = b.vertex(-hx, -hy, hz, 0.0, 0.0, 1.0, 0.0, 1.0)
  let bb = b.vertex(hx, -hy, hz, 0.0, 0.0, 1.0, 1.0, 1.0)
  let c = b.vertex(hx, hy, hz, 0.0, 0.0, 1.0, 1.0, 0.0)
  let d = b.vertex(-hx, hy, hz, 0.0, 0.0, 1.0, 0.0, 0.0)
  b.quad(a, bb, c, d)
  // -Z back
  let a = b.vertex(hx, -hy, -hz, 0.0, 0.0, -1.0, 0.0, 1.0)
  let bb = b.vertex(-hx, -hy, -hz, 0.0, 0.0, -1.0, 1.0, 1.0)
  let c = b.vertex(-hx, hy, -hz, 0.0, 0.0, -1.0, 1.0, 0.0)
  let d = b.vertex(hx, hy, -hz, 0.0, 0.0, -1.0, 0.0, 0.0)
  b.quad(a, bb, c, d)
  // +X right（从 +X 看：屏幕右 = -Z）
  let a = b.vertex(hx, -hy, hz, 1.0, 0.0, 0.0, 0.0, 1.0)
  let bb = b.vertex(hx, -hy, -hz, 1.0, 0.0, 0.0, 1.0, 1.0)
  let c = b.vertex(hx, hy, -hz, 1.0, 0.0, 0.0, 1.0, 0.0)
  let d = b.vertex(hx, hy, hz, 1.0, 0.0, 0.0, 0.0, 0.0)
  b.quad(a, bb, c, d)
  // -X left（从 -X 看：屏幕右 = +Z）
  let a = b.vertex(-hx, -hy, -hz, -1.0, 0.0, 0.0, 0.0, 1.0)
  let bb = b.vertex(-hx, -hy, hz, -1.0, 0.0, 0.0, 1.0, 1.0)
  let c = b.vertex(-hx, hy, hz, -1.0, 0.0, 0.0, 1.0, 0.0)
  let d = b.vertex(-hx, hy, -hz, -1.0, 0.0, 0.0, 0.0, 0.0)
  b.quad(a, bb, c, d)
  // +Y top（从上看：屏幕右 = +X，屏幕下 = +Z）
  let a = b.vertex(-hx, hy, hz, 0.0, 1.0, 0.0, 0.0, 1.0)
  let bb = b.vertex(hx, hy, hz, 0.0, 1.0, 0.0, 1.0, 1.0)
  let c = b.vertex(hx, hy, -hz, 0.0, 1.0, 0.0, 1.0, 0.0)
  let d = b.vertex(-hx, hy, -hz, 0.0, 1.0, 0.0, 0.0, 0.0)
  b.quad(a, bb, c, d)
  // -Y bottom（从下看）
  let a = b.vertex(-hx, -hy, -hz, 0.0, -1.0, 0.0, 0.0, 1.0)
  let bb = b.vertex(hx, -hy, -hz, 0.0, -1.0, 0.0, 1.0, 1.0)
  let c = b.vertex(hx, -hy, hz, 0.0, -1.0, 0.0, 1.0, 0.0)
  let d = b.vertex(-hx, -hy, hz, 0.0, -1.0, 0.0, 0.0, 0.0)
  b.quad(a, bb, c, d)
  b.build()
}

/// 球体（UV 球；`seg_lon` 经线段数、`seg_lat` 纬线段数）。
/// UV：u 沿经度 0..1，v 从北极 0 到南极 1；lon=0 在 +Z 正面，lon 增大向右（+X）。
pub fn Mesh::sphere(radius : Float, seg_lon : Int, seg_lat : Int) -> Mesh {
  let lon = if seg_lon < 3 { 3 } else { seg_lon }
  let lat = if seg_lat < 2 { 2 } else { seg_lat }
  let b = MeshBuilder::new()
  let mut j = 0
  while j <= lat {
    let v : Float = Float::from_int(j) / Float::from_int(lat)
    let phi : Float = (v - 0.5) * 3.141592653589793
    let cp = @math.cosf(phi)
    let sp = @math.sinf(phi)
    let mut i = 0
    while i <= lon {
      let u : Float = Float::from_int(i) / Float::from_int(lon)
      let theta : Float = u * 6.283185307179586
      let x = cp * @math.sinf(theta)
      let z = cp * @math.cosf(theta)
      let _ = b.vertex(x * radius, sp * radius, z * radius, x, sp, z, u, v)
      i += 1
    }
    j += 1
  }
  let cols = lon + 1
  j = 0
  while j < lat {
    let mut i = 0
    while i < lon {
      let u0 = j * cols + i
      let u1 = j * cols + i + 1
      let l0 = (j + 1) * cols + i
      let l1 = (j + 1) * cols + i + 1
      // 外侧看 CCW：l0 → l1 → u1，l0 → u1 → u0
      b.tri(l0, l1, u1)
      b.tri(l0, u1, u0)
      i += 1
    }
    j += 1
  }
  b.build()
}

/// 圆柱（`radius`、`height`，含上下盖；轴向 Y；`segs` 侧面分段）。
/// 侧面 UV：u 沿圆周（0 在 +Z 正面），v 顶部 0 → 底部 1；盖子为圆盘 UV。
pub fn Mesh::cylinder(radius : Float, height : Float, segs : Int) -> Mesh {
  let n = if segs < 3 { 3 } else { segs }
  let b = MeshBuilder::new()
  let hy = height * 0.5
  // 侧面
  let mut i = 0
  while i <= n {
    let u : Float = Float::from_int(i) / Float::from_int(n)
    let th = u * 6.283185307179586
    let sx = @math.sinf(th)
    let sz = @math.cosf(th)
    let _ = b.vertex(sx * radius, hy, sz * radius, sx, 0.0, sz, u, 0.0)
    let _ = b.vertex(sx * radius, -hy, sz * radius, sx, 0.0, sz, u, 1.0)
    i += 1
  }
  i = 0
  while i < n {
    let t0 = i * 2
    let b0 = t0 + 1
    let t1 = (i + 1) * 2
    let b1 = t1 + 1
    b.tri(b0, b1, t1)
    b.tri(b0, t1, t0)
    i += 1
  }
  // 上盖 (+Y)
  let ct = b.vertex(0.0, hy, 0.0, 0.0, 1.0, 0.0, 0.5, 0.5)
  let mut first_t = -1
  let mut prev_t = -1
  i = 0
  while i <= n {
    let u : Float = Float::from_int(i) / Float::from_int(n)
    let th = u * 6.283185307179586
    let sx = @math.sinf(th)
    let sz = @math.cosf(th)
    let vi = b.vertex(
      sx * radius,
      hy,
      sz * radius,
      0.0,
      1.0,
      0.0,
      0.5 + 0.5 * sx,
      0.5 + 0.5 * sz,
    )
    if i > 0 {
      b.tri(ct, prev_t, vi)
    } else {
      first_t = vi
    }
    prev_t = vi
    i += 1
  }
  let _ = first_t
  // 下盖 (-Y)
  let cb = b.vertex(0.0, -hy, 0.0, 0.0, -1.0, 0.0, 0.5, 0.5)
  let mut prev_b = -1
  i = 0
  while i <= n {
    let u : Float = Float::from_int(i) / Float::from_int(n)
    let th = u * 6.283185307179586
    let sx = @math.sinf(th)
    let sz = @math.cosf(th)
    let vi = b.vertex(
      sx * radius,
      -hy,
      sz * radius,
      0.0,
      -1.0,
      0.0,
      0.5 + 0.5 * sx,
      0.5 - 0.5 * sz,
    )
    if i > 0 {
      b.tri(cb, vi, prev_b)
    }
    prev_b = vi
    i += 1
  }
  b.build()
}

/// XZ 平面网格地板（y=0，尺寸 size × size；法线 +Y；细分 seg × seg；UV 0..1 平铺）。
/// 用于场景地面/棋盘格/网格线展示。
pub fn Mesh::grid(size : Float, seg : Int) -> Mesh {
  let n = if seg < 1 { 1 } else { seg }
  let b = MeshBuilder::new()
  let hs = size * 0.5
  let mut j = 0
  while j <= n {
    let v : Float = Float::from_int(j) / Float::from_int(n)
    let z = -hs + size * v
    let mut i = 0
    while i <= n {
      let u : Float = Float::from_int(i) / Float::from_int(n)
      let x = -hs + size * u
      let _ = b.vertex(x, 0.0, z, 0.0, 1.0, 0.0, u, v)
      i += 1
    }
    j += 1
  }
  let cols = n + 1
  j = 0
  while j < n {
    let mut i = 0
    while i < n {
      let tl = j * cols + i
      let tr = j * cols + i + 1
      let bl = (j + 1) * cols + i
      let br = (j + 1) * cols + i + 1
      // 从 +Y 上方看：bl → br → tr 为逆时针（z 向屏幕下）
      b.tri(bl, br, tr)
      b.tri(bl, tr, tl)
      i += 1
    }
    j += 1
  }
  b.build()
}

/// 返回应用矩阵后的新网格（法线用 `m.normal_matrix()`；位置用 `m`）。
pub fn Mesh::transform(self : Mesh, m : Mat4) -> Mesh {
  let nm = m.normal_matrix()
  let nv = self.vertex_count()
  let pos : FixedArray[Float] = FixedArray::make(nv * 3, 0.0)
  let nrm : FixedArray[Float] = FixedArray::make(nv * 3, 0.0)
  let mut i = 0
  while i < nv {
    let p = m.transform_point({
      x: self.positions[i * 3],
      y: self.positions[i * 3 + 1],
      z: self.positions[i * 3 + 2],
    })
    pos[i * 3] = p.x
    pos[i * 3 + 1] = p.y
    pos[i * 3 + 2] = p.z
    let n = nm.transform_dir({
      x: self.normals[i * 3],
      y: self.normals[i * 3 + 1],
      z: self.normals[i * 3 + 2],
    })
    let nn = n.normalize()
    nrm[i * 3] = nn.x
    nrm[i * 3 + 1] = nn.y
    nrm[i * 3 + 2] = nn.z
    i += 1
  }
  {
    positions: pos,
    normals: nrm,
    uvs: self.uvs,
    indices: self.indices,
  }
}

/// 按三角形面积加权重算法线（平滑法线；适用于平面/规则网格）。
pub fn Mesh::recompute_normals(self : Mesh) -> Unit {
  let nv = self.vertex_count()
  let acc : FixedArray[Float] = FixedArray::make(nv * 3, 0.0)
  let mut t = 0
  let nt = self.indices.length() / 3
  while t < nt {
    let ia = self.indices[t * 3]
    let ib = self.indices[t * 3 + 1]
    let ic = self.indices[t * 3 + 2]
    let ax = self.positions[ia * 3]
    let ay = self.positions[ia * 3 + 1]
    let az = self.positions[ia * 3 + 2]
    let bx = self.positions[ib * 3]
    let by = self.positions[ib * 3 + 1]
    let bz = self.positions[ib * 3 + 2]
    let cx = self.positions[ic * 3]
    let cy = self.positions[ic * 3 + 1]
    let cz = self.positions[ic * 3 + 2]
    let e1x = bx - ax
    let e1y = by - ay
    let e1z = bz - az
    let e2x = cx - ax
    let e2y = cy - ay
    let e2z = cz - az
    let nx = e1y * e2z - e1z * e2y
    let ny = e1z * e2x - e1x * e2z
    let nz = e1x * e2y - e1y * e2x
    acc[ia * 3] += nx
    acc[ia * 3 + 1] += ny
    acc[ia * 3 + 2] += nz
    acc[ib * 3] += nx
    acc[ib * 3 + 1] += ny
    acc[ib * 3 + 2] += nz
    acc[ic * 3] += nx
    acc[ic * 3 + 1] += ny
    acc[ic * 3 + 2] += nz
    t += 1
  }
  let mut i = 0
  while i < nv {
    let n = {
      x: acc[i * 3],
      y: acc[i * 3 + 1],
      z: acc[i * 3 + 2],
    }.normalize()
    self.normals[i * 3] = n.x
    self.normals[i * 3 + 1] = n.y
    self.normals[i * 3 + 2] = n.z
    i += 1
  }
}

// ============================================================================
// OBJ 最小子集加载：v / vt / vn / f（支持 `v`、`v/vt`、`v//vn`、`v/vt/vn`、负索引、多边形扇形三角化）
// ============================================================================
// 约定：OBJ 的 vt 原点在左下；本引擎纹理 v 向下（左上原点），加载时自动 `v' = 1 - v`。
// 缺失 vn 时用面法线（按面顶点展开，等价 flat shading）；缺失 vt 时 uv=(0,0)。
// 忽略 mtllib/usemtl/o/g/s 等其它语句；顶点按面展开（每个面顶点独立，适合硬边/分面法线）。

priv struct ObjScan {
  data : FixedArray[Byte]
  len : Int
  mut pos : Int
}

fn is_obj_ws(b : Int) -> Bool {
  b == 32 || b == 9 || b == 13
}

fn ObjScan::next_token(self : ObjScan) -> (Int, Int)? {
  let data = self.data
  let n = self.len
  let mut i = self.pos
  while i < n && is_obj_ws(data[i].to_int()) {
    i += 1
  }
  if i >= n || data[i].to_int() == 10 {
    self.pos = i + 1
    return None
  }
  if data[i].to_int() == 35 {
    while i < n && data[i].to_int() != 10 {
      i += 1
    }
    self.pos = i + 1
    return None
  }
  let s = i
  while i < n && !is_obj_ws(data[i].to_int()) && data[i].to_int() != 10 {
    i += 1
  }
  self.pos = i
  Some((s, i))
}

fn ObjScan::skip_line(self : ObjScan) -> Unit {
  let data = self.data
  let n = self.len
  let mut i = self.pos
  while i < n && data[i].to_int() != 10 {
    i += 1
  }
  self.pos = i + 1
}

fn tok_eq(data : FixedArray[Byte], s : Int, e : Int, lit : String) -> Bool {
  let lb = @utf8.encode(lit).to_fixedarray()
  if e - s != lb.length() {
    return false
  }
  let mut i = 0
  while i < lb.length() {
    if data[s + i].to_int() != lb[i].to_int() {
      return false
    }
    i += 1
  }
  true
}

/// 内部：解析 ASCII 浮点（OBJ 数值；支持符号/小数/指数）。
fn parse_obj_float(data : FixedArray[Byte], s : Int, e : Int) -> Float {
  let mut i = s
  let mut sign : Double = 1.0
  if i < e {
    let c = data[i].to_int()
    if c == 45 {
      sign = -1.0
      i += 1
    } else if c == 43 {
      i += 1
    }
  }
  let mut v : Double = 0.0
  while i < e {
    let c = data[i].to_int()
    if c >= 48 && c <= 57 {
      v = v * 10.0 + Float::from_int(c - 48).to_double()
      i += 1
    } else {
      break
    }
  }
  if i < e && data[i].to_int() == 46 {
    i += 1
    let mut scale : Double = 0.1
    while i < e {
      let c = data[i].to_int()
      if c >= 48 && c <= 57 {
        v = v + Float::from_int(c - 48).to_double() * scale
        scale = scale * 0.1
        i += 1
      } else {
        break
      }
    }
  }
  if i < e {
    let c = data[i].to_int()
    if c == 101 || c == 69 {
      i += 1
      let mut esign : Double = 1.0
      if i < e && data[i].to_int() == 45 {
        esign = -1.0
        i += 1
      } else if i < e && data[i].to_int() == 43 {
        i += 1
      }
      let mut ev : Int = 0
      while i < e {
        let d = data[i].to_int()
        if d >= 48 && d <= 57 {
          ev = ev * 10 + (d - 48)
          i += 1
        } else {
          break
        }
      }
      let mut k = 0
      let mut mul : Double = 1.0
      while k < ev {
        mul = mul * 10.0
        k += 1
      }
      if esign < 0.0 {
        v = v / mul
      } else {
        v = v * mul
      }
    }
  }
  Float::from_double(sign * v)
}

/// 内部：解析整数（索引；支持负号）。
fn parse_obj_int(data : FixedArray[Byte], s : Int, e : Int) -> Int {
  let mut i = s
  let mut sign = 1
  if i < e && data[i].to_int() == 45 {
    sign = -1
    i += 1
  }
  let mut v = 0
  while i < e {
    let c = data[i].to_int()
    if c >= 48 && c <= 57 {
      v = v * 10 + (c - 48)
      i += 1
    } else {
      break
    }
  }
  sign * v
}

/// 内部：读取同一行的 n 个浮点（用于 v/vt/vn），不足/非数字时停止。
fn ObjScan::read_floats(self : ObjScan, n : Int) -> Array[Float] {
  let out : Array[Float] = []
  let mut i = 0
  while i < n {
    match self.next_token() {
      None => break
      Some((s, e)) => {
        out.push(parse_obj_float(self.data, s, e))
      }
    }
    i += 1
  }
  out
}

/// 解析 OBJ 文本（最小子集）为网格。
/// 支持 `v x y z`、`vt u v`、`vn x y z`、`f`（`v` / `v/vt` / `v//vn` / `v/vt/vn`、负相对索引、多边形扇形三角化）。
/// 缺失法线用面法线；vt 的 v 自动翻转以匹配本引擎「v 向下」约定；忽略材质/组等语句。
pub fn Mesh::from_obj(source : String) -> Mesh {
  let data = @utf8.encode(source).to_fixedarray()
  let len = data.length()
  let sc : ObjScan = { data, len, pos: 0 }
  let vpos : Array[Float] = []
  let vuv : Array[Float] = []
  let vnrm : Array[Float] = []
  let out_pos : Array[Float] = []
  let out_nrm : Array[Float] = []
  let out_uv : Array[Float] = []
  let out_idx : Array[Int] = []
  let mut any_missing_normal = false
  let mut go = true
  while go {
    match sc.next_token() {
      None => {
        if sc.pos >= len {
          go = false
        }
      }
      Some((s, e)) => {
        if tok_eq(data, s, e, "v") {
          let a = sc.read_floats(3)
          if a.length() == 3 {
            vpos.push(a[0])
            vpos.push(a[1])
            vpos.push(a[2])
          }
        } else if tok_eq(data, s, e, "vt") {
          let a = sc.read_floats(2)
          if a.length() == 2 {
            vuv.push(a[0])
            vuv.push(a[1])
          }
        } else if tok_eq(data, s, e, "vn") {
          let a = sc.read_floats(3)
          if a.length() == 3 {
            vnrm.push(a[0])
            vnrm.push(a[1])
            vnrm.push(a[2])
          }
        } else if tok_eq(data, s, e, "f") {
          let nv = vpos.length() / 3
          let nvt = vuv.length() / 2
          let nvn = vnrm.length() / 3
          let face_local : Array[Int] = []
          let mut more = true
          while more {
            match sc.next_token() {
              None => more = false
              Some((ts, te)) => {
                let parts : Array[Int] = []
                let mut p = ts
                let mut q = ts
                while q <= te {
                  if q == te || data[q].to_int() == 47 {
                    parts.push(p)
                    parts.push(q)
                    p = q + 1
                  }
                  q += 1
                }
                let np = parts.length() / 2
                if np >= 1 && nv > 0 {
                  let raw_v = parse_obj_int(data, parts[0], parts[1])
                  let vi = if raw_v > 0 { raw_v - 1 } else { nv + raw_v }
                  if vi >= 0 && vi < nv {
                    let mut u : Float = 0.0
                    let mut vv : Float = 0.0
                    if np >= 2 && parts[3] > parts[2] && nvt > 0 {
                      let raw_t = parse_obj_int(data, parts[2], parts[3])
                      let ti = if raw_t > 0 { raw_t - 1 } else { nvt + raw_t }
                      if ti >= 0 && ti < nvt {
                        u = vuv[ti * 2]
                        vv = (1.0 : Float) - vuv[ti * 2 + 1]
                      }
                    }
                    let mut nx : Float = 0.0
                    let mut ny : Float = 0.0
                    let mut nz : Float = 0.0
                    let mut has_n = false
                    if np >= 3 && parts[5] > parts[4] && nvn > 0 {
                      let raw_n = parse_obj_int(data, parts[4], parts[5])
                      let ni = if raw_n > 0 { raw_n - 1 } else { nvn + raw_n }
                      if ni >= 0 && ni < nvn {
                        nx = vnrm[ni * 3]
                        ny = vnrm[ni * 3 + 1]
                        nz = vnrm[ni * 3 + 2]
                        has_n = true
                      }
                    }
                    if !has_n {
                      any_missing_normal = true
                    }
                    let idx = out_pos.length() / 3
                    out_pos.push(vpos[vi * 3])
                    out_pos.push(vpos[vi * 3 + 1])
                    out_pos.push(vpos[vi * 3 + 2])
                    out_nrm.push(nx)
                    out_nrm.push(ny)
                    out_nrm.push(nz)
                    out_uv.push(u)
                    out_uv.push(vv)
                    face_local.push(idx)
                  }
                }
              }
            }
          }
          let nf = face_local.length()
          if nf >= 3 {
            let mut k = 1
            while k + 1 < nf {
              out_idx.push(face_local[0])
              out_idx.push(face_local[k])
              out_idx.push(face_local[k + 1])
              k += 1
            }
          }
        } else {
          sc.skip_line()
        }
      }
    }
  }
  let mesh = Mesh::from_arrays(out_pos, out_nrm, out_uv, out_idx)
  if any_missing_normal && mesh.vertex_count() > 0 {
    mesh.recompute_normals()
  }
  mesh
}

/// `Mesh::from_obj` 的别名（语义更明确：解析 OBJ 文本）。
pub fn parse_obj(source : String) -> Mesh {
  Mesh::from_obj(source)
}
