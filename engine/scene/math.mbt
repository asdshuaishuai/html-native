// hn/engine/scene — 3D 数学：Vec2/3/4、Mat4（列主序）、TRS、相机矩阵、法线矩阵。
//
// 坐标系（世界/相机/网格）：
// - 右手系：X 向右，Y 向上，Z 朝向观察者（屏幕外）。
// - 相机位于 eye，看向 target；view 空间里相机看向 -Z（OpenGL 约定）。
// - Mat4 列主序：`m[col * 4 + row]`，与 CSS/OpenGL 一致；变换向量时 v' = M * v。
// - 投影把 view 空间 z ∈ [-far, -near] 映射到 NDC z ∈ [0, 1]（z 越小越近）。
// - 屏幕映射：sx = (ndc_x * 0.5 + 0.5) * w, sy = (0.5 - ndc_y * 0.5) * h。
// - 法线：使用 model 矩阵的左上 3x3 逆转置（`Mat4::normal_matrix`），再归一化。
//
// 注意：CSS 3D 的矩阵/公式见 `css3d.mbt`；CSS 局部坐标 y 向下，本文件的网格世界 y 向上。

/// 2D 向量。
pub(all) struct Vec2 {
  x : Float
  y : Float
}

/// 构造 Vec2。
pub fn vec2(x : Float, y : Float) -> Vec2 {
  { x, y }
}

/// 3D 向量。
pub(all) struct Vec3 {
  x : Float
  y : Float
  z : Float
}

/// 构造 Vec3。
pub fn vec3(x : Float, y : Float, z : Float) -> Vec3 {
  { x, y, z }
}

/// 3D 向量加法。
pub fn Vec3::add(self : Vec3, o : Vec3) -> Vec3 {
  { x: self.x + o.x, y: self.y + o.y, z: self.z + o.z }
}

/// 3D 向量减法。
pub fn Vec3::sub(self : Vec3, o : Vec3) -> Vec3 {
  { x: self.x - o.x, y: self.y - o.y, z: self.z - o.z }
}

/// 3D 向量缩放。
pub fn Vec3::scale(self : Vec3, f : Float) -> Vec3 {
  { x: self.x * f, y: self.y * f, z: self.z * f }
}

/// 取反。
pub fn Vec3::neg(self : Vec3) -> Vec3 {
  { x: -self.x, y: -self.y, z: -self.z }
}

/// 点积。
pub fn Vec3::dot(self : Vec3, o : Vec3) -> Float {
  self.x * o.x + self.y * o.y + self.z * o.z
}

/// 叉积（右手系）。
pub fn Vec3::cross(self : Vec3, o : Vec3) -> Vec3 {
  {
    x: self.y * o.z - self.z * o.y,
    y: self.z * o.x - self.x * o.z,
    z: self.x * o.y - self.y * o.x,
  }
}

/// 长度。
pub fn Vec3::length(self : Vec3) -> Float {
  (self.x * self.x + self.y * self.y + self.z * self.z).sqrt()
}

/// 归一化（零向量返回 (0,0,1)）。
pub fn Vec3::normalize(self : Vec3) -> Vec3 {
  let l = self.length()
  if l > 0.000001 {
    let inv : Float = 1.0 / l
    { x: self.x * inv, y: self.y * inv, z: self.z * inv }
  } else {
    { x: 0.0, y: 0.0, z: 1.0 }
  }
}

/// 4D 齐次向量。
pub(all) struct Vec4 {
  x : Float
  y : Float
  z : Float
  w : Float
}

/// 构造 Vec4。
pub fn vec4(x : Float, y : Float, z : Float, w : Float) -> Vec4 {
  { x, y, z, w }
}

/// 4x4 矩阵（列主序：`m[col*4 + row]`）。
pub(all) struct Mat4 {
  m : FixedArray[Float]
}

/// 内部：列主序数组字面量 → Mat4。
fn mat4_from_cols(
  m00 : Float,
  m10 : Float,
  m20 : Float,
  m30 : Float,
  m01 : Float,
  m11 : Float,
  m21 : Float,
  m31 : Float,
  m02 : Float,
  m12 : Float,
  m22 : Float,
  m32 : Float,
  m03 : Float,
  m13 : Float,
  m23 : Float,
  m33 : Float,
) -> Mat4 {
  {
    m: [
      m00, m10, m20, m30, m01, m11, m21, m31, m02, m12, m22, m32, m03, m13, m23, m33,
    ],
  }
}

/// 单位矩阵。
pub fn mat4_identity() -> Mat4 {
  mat4_from_cols(
    1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0,
  )
}

/// 矩阵乘法 `a * b`（先应用 b，再应用 a）。
pub fn mat4_mul(a : Mat4, b : Mat4) -> Mat4 {
  let am : FixedArray[Float] = a.m
  let bm : FixedArray[Float] = b.m
  let out : FixedArray[Float] = FixedArray::make(16, 0.0)
  let mut col = 0
  while col < 4 {
    let mut row = 0
    while row < 4 {
      let mut s : Float = 0.0
      let mut k = 0
      while k < 4 {
        s += am[k * 4 + row] * bm[col * 4 + k]
        k += 1
      }
      out[col * 4 + row] = s
      row += 1
    }
    col += 1
  }
  { m: out }
}

/// 平移矩阵。
pub fn mat4_translate(x : Float, y : Float, z : Float) -> Mat4 {
  mat4_from_cols(
    1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, x, y, z, 1.0,
  )
}

/// 缩放矩阵。
pub fn mat4_scale(x : Float, y : Float, z : Float) -> Mat4 {
  mat4_from_cols(
    x, 0.0, 0.0, 0.0, 0.0, y, 0.0, 0.0, 0.0, 0.0, z, 0.0, 0.0, 0.0, 0.0, 1.0,
  )
}

/// 绕 X 轴旋转（度；右手系，右手定则：+Y 转向 +Z）。
pub fn mat4_rotate_x(deg : Float) -> Mat4 {
  let r = deg * 0.017453292519943295
  let c = @math.cosf(r)
  let s = @math.sinf(r)
  mat4_from_cols(
    1.0, 0.0, 0.0, 0.0, 0.0, c, s, 0.0, 0.0, -s, c, 0.0, 0.0, 0.0, 0.0, 1.0,
  )
}

/// 绕 Y 轴旋转（度；右手系：+Z 转向 +X，即 +X 转向 -Z）。
pub fn mat4_rotate_y(deg : Float) -> Mat4 {
  let r = deg * 0.017453292519943295
  let c = @math.cosf(r)
  let s = @math.sinf(r)
  mat4_from_cols(
    c, 0.0, -s, 0.0, 0.0, 1.0, 0.0, 0.0, s, 0.0, c, 0.0, 0.0, 0.0, 0.0, 1.0,
  )
}

/// 绕 Z 轴旋转（度；右手系：+X 转向 +Y）。
pub fn mat4_rotate_z(deg : Float) -> Mat4 {
  let r = deg * 0.017453292519943295
  let c = @math.cosf(r)
  let s = @math.sinf(r)
  mat4_from_cols(
    c, s, 0.0, 0.0, -s, c, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0,
  )
}

/// 2D 斜切（skewX/skewY，角度制）：x' = x + tan(ax)*y，y' = tan(ay)*x + y。
pub fn mat4_skew(x_deg : Float, y_deg : Float) -> Mat4 {
  let tx = @math.tanf(x_deg * 0.017453292519943295)
  let ty = @math.tanf(y_deg * 0.017453292519943295)
  mat4_from_cols(1.0, ty, 0.0, 0.0, tx, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0)
}

/// 从列主序 16 值构造矩阵（CSS matrix3d 顺序；matrix(a,b,c,d,e,f) 由调用方展开）。
pub fn mat4_from_cols_pub(vals : Array[Double]) -> Mat4 {
  let m : FixedArray[Float] = FixedArray::make(16, 0.0)
  let mut i = 0
  while i < 16 && i < vals.length() {
    m[i] = Float::from_double(vals[i])
    i += 1
  }
  { m }
}

/// 绕任意轴旋转（度；轴自动归一化）。
pub fn mat4_rotate_axis(axis : Vec3, deg : Float) -> Mat4 {
  let a = axis.normalize()
  let r = deg * 0.017453292519943295
  let c = @math.cosf(r)
  let s = @math.sinf(r)
  let t : Float = 1.0 - c
  let x = a.x
  let y = a.y
  let z = a.z
  mat4_from_cols(
    t * x * x + c,
    t * x * y + s * z,
    t * x * z - s * y,
    0.0,
    t * x * y - s * z,
    t * y * y + c,
    t * y * z + s * x,
    0.0,
    t * x * z + s * y,
    t * y * z - s * x,
    t * z * z + c,
    0.0,
    0.0,
    0.0,
    0.0,
    1.0,
  )
}

/// 透视投影矩阵（右手系，view 空间看向 -Z；NDC z ∈ [0,1]）。
/// fov_y_deg 垂直视场角；near/far 为沿 -Z 的正距离。
pub fn mat4_perspective(
  fov_y_deg : Float,
  aspect : Float,
  near : Float,
  far : Float,
) -> Mat4 {
  let fovy = fov_y_deg * 0.017453292519943295
  let f : Float = 1.0 / @math.tanf(fovy * 0.5)
  let a = if aspect.abs() > 0.000001 { aspect } else { 1.0 }
  mat4_from_cols(
    f / a,
    0.0,
    0.0,
    0.0,
    0.0,
    f,
    0.0,
    0.0,
    0.0,
    0.0,
    far / (near - far),
    -1.0,
    0.0,
    0.0,
    far * near / (near - far),
    0.0,
  )
}

/// 正交投影矩阵（左手？不：view 空间看向 -Z；NDC z ∈ [0,1]）。
pub fn mat4_ortho(
  left : Float,
  right : Float,
  bottom : Float,
  top : Float,
  near : Float,
  far : Float,
) -> Mat4 {
  let rl = right - left
  let tb = top - bottom
  let fn_ = far - near
  mat4_from_cols(
    2.0 / rl,
    0.0,
    0.0,
    0.0,
    0.0,
    2.0 / tb,
    0.0,
    0.0,
    0.0,
    0.0,
    -1.0 / fn_,
    0.0,
    -(right + left) / rl,
    -(top + bottom) / tb,
    -near / fn_,
    1.0,
  )
}

/// 视图矩阵（lookAt：相机在 eye 看向 target，up 为上方向）。
pub fn mat4_look_at(eye : Vec3, target : Vec3, up : Vec3) -> Mat4 {
  let f = target.sub(eye).normalize()
  let s = f.cross(up).normalize()
  let u = s.cross(f)
  mat4_from_cols(
    s.x,
    u.x,
    -f.x,
    0.0,
    s.y,
    u.y,
    -f.y,
    0.0,
    s.z,
    u.z,
    -f.z,
    0.0,
    -s.dot(eye),
    -u.dot(eye),
    f.dot(eye),
    1.0,
  )
}

/// TRS 矩阵：`T * Ry * Rx * Rz * S`（先缩放，再绕 Z、X、Y 旋转，最后平移）。
pub fn mat4_trs(translation : Vec3, rotate_deg : Vec3, scale : Vec3) -> Mat4 {
  let t = mat4_translate(translation.x, translation.y, translation.z)
  let r = mat4_mul(
    mat4_rotate_y(rotate_deg.y),
    mat4_mul(mat4_rotate_x(rotate_deg.x), mat4_rotate_z(rotate_deg.z)),
  )
  let s = mat4_scale(scale.x, scale.y, scale.z)
  mat4_mul(t, mat4_mul(r, s))
}

/// 变换点（w=1，返回齐次 Vec4）。
pub fn Mat4::transform_vec4(self : Mat4, v : Vec4) -> Vec4 {
  let m : FixedArray[Float] = self.m
  {
    x: m[0] * v.x + m[4] * v.y + m[8] * v.z + m[12] * v.w,
    y: m[1] * v.x + m[5] * v.y + m[9] * v.z + m[13] * v.w,
    z: m[2] * v.x + m[6] * v.y + m[10] * v.z + m[14] * v.w,
    w: m[3] * v.x + m[7] * v.y + m[11] * v.z + m[15] * v.w,
  }
}

/// 变换点（w=1，忽略 w 分量，返回 xyz）。
pub fn Mat4::transform_point(self : Mat4, p : Vec3) -> Vec3 {
  let v = self.transform_vec4({ x: p.x, y: p.y, z: p.z, w: 1.0 })
  { x: v.x, y: v.y, z: v.z }
}

/// 变换方向（忽略平移；w=0）。
pub fn Mat4::transform_dir(self : Mat4, d : Vec3) -> Vec3 {
  let m : FixedArray[Float] = self.m
  {
    x: m[0] * d.x + m[4] * d.y + m[8] * d.z,
    y: m[1] * d.x + m[5] * d.y + m[9] * d.z,
    z: m[2] * d.x + m[6] * d.y + m[10] * d.z,
  }
}

/// 法线矩阵：左上 3x3 的逆转置（嵌入 4x4，平移为 0）。
/// 用于非均匀缩放/剪切下的法线变换；用法：`n' = model.normal_matrix().transform_dir(n)`。
pub fn Mat4::normal_matrix(self : Mat4) -> Mat4 {
  let m : FixedArray[Float] = self.m
  let a00 = m[0]
  let a10 = m[1]
  let a20 = m[2]
  let a01 = m[4]
  let a11 = m[5]
  let a21 = m[6]
  let a02 = m[8]
  let a12 = m[9]
  let a22 = m[10]
  // 3x3 行列式（列主序：a[row][col] 记法）
  let c00 = a11 * a22 - a12 * a21
  let c01 = a12 * a20 - a10 * a22
  let c02 = a10 * a21 - a11 * a20
  let c10 = a02 * a21 - a01 * a22
  let c11 = a00 * a22 - a02 * a20
  let c12 = a01 * a20 - a00 * a21
  let c20 = a01 * a12 - a02 * a11
  let c21 = a02 * a10 - a00 * a12
  let c22 = a00 * a11 - a01 * a10
  let det = a00 * c00 + a01 * c01 + a02 * c02
  if det.abs() < 0.0000001 {
    return mat4_identity()
  }
  let inv : Float = 1.0 / det
  // inverse = adj / det；adj 的元素按列主序：inv[col*4+row] = cofactor[col][row] / det
  // 余子式矩阵（转置后）：
  // inv(row,col) = cofactor(col,row)/det；列主序 m[col*4+row]
  mat4_from_cols(
    c00 * inv,
    c10 * inv,
    c20 * inv,
    0.0,
    c01 * inv,
    c11 * inv,
    c21 * inv,
    0.0,
    c02 * inv,
    c12 * inv,
    c22 * inv,
    0.0,
    0.0,
    0.0,
    0.0,
    1.0,
  )
}

/// 欧拉角（度，Rx/Ry/Rz 顺序组合：`Ry * Rx * Rz`）→ Mat4 旋转矩阵。
pub fn mat4_euler(rx : Float, ry : Float, rz : Float) -> Mat4 {
  mat4_mul(
    mat4_rotate_y(ry),
    mat4_mul(mat4_rotate_x(rx), mat4_rotate_z(rz)),
  )
}

/// 把角度限制到 (-180, 180]。
pub fn wrap_deg(a : Float) -> Float {
  let mut x = a
  while x > 180.0 {
    x -= 360.0
  }
  while x <= -180.0 {
    x += 360.0
  }
  x
}

/// 线性插值（Float）。
pub fn lerp_f(a : Float, b : Float, t : Float) -> Float {
  a + (b - a) * t
}

/// 平滑步进（0..1）。
pub fn smoothstep(edge0 : Float, edge1 : Float, x : Float) -> Float {
  let t = ((x - edge0) / (edge1 - edge0)).clamp(min=0.0, max=1.0)
  t * t * ((3.0 : Float) - 2.0 * t)
}
