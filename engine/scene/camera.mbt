// hn/engine/scene — 相机：透视/正交、lookAt、orbit。

/// 相机。`eye/target/up` 为世界坐标；`fov_y` 度；`ortho` 时用 `ortho_height`（世界单位）。
/// `aspect` 为 0 时由渲染视口宽高比决定；否则用固定值。
pub(all) struct Camera {
  mut eye : Vec3
  mut target : Vec3
  mut up : Vec3
  mut fov_y : Float
  mut near : Float
  mut far : Float
  mut ortho : Bool
  mut ortho_height : Float
  mut aspect : Float
}

/// 透视相机。
pub fn Camera::perspective(
  eye : Vec3,
  target : Vec3,
  up : Vec3,
  fov_y : Float,
  near : Float,
  far : Float,
) -> Camera {
  {
    eye,
    target,
    up,
    fov_y,
    near,
    far,
    ortho: false,
    ortho_height: 2.0,
    aspect: 0.0,
  }
}

/// 正交相机（`height` 为垂直可见世界高度）。
pub fn Camera::ortho(
  eye : Vec3,
  target : Vec3,
  up : Vec3,
  height : Float,
  near : Float,
  far : Float,
) -> Camera {
  {
    eye,
    target,
    up,
    fov_y: 45.0,
    near,
    far,
    ortho: true,
    ortho_height: height,
    aspect: 0.0,
  }
}

/// 轨道相机：绕 `target` 以 `distance` 半径、`yaw_deg`/`pitch_deg` 放置 eye。
/// yaw=0 时相机在 +Z 正前方；yaw 增大绕 +Y 向右转；pitch 为正时相机抬高俯视。
pub fn Camera::orbit(
  target : Vec3,
  distance : Float,
  yaw_deg : Float,
  pitch_deg : Float,
  fov_y : Float,
) -> Camera {
  let yaw = yaw_deg * 0.017453292519943295
  let pitch = pitch_deg * 0.017453292519943295
  let cp = @math.cosf(pitch)
  let eye = {
    x: target.x + distance * cp * @math.sinf(yaw),
    y: target.y + distance * @math.sinf(pitch),
    z: target.z + distance * cp * @math.cosf(yaw),
  }
  Camera::perspective(eye, target, { x: 0.0, y: 1.0, z: 0.0 }, fov_y, 0.05, 100.0)
}

/// 视图矩阵。
pub fn Camera::view(self : Camera) -> Mat4 {
  mat4_look_at(self.eye, self.target, self.up)
}

/// 投影矩阵（`aspect` 为宽/高）。
pub fn Camera::projection(self : Camera, aspect : Float) -> Mat4 {
  let a = if self.aspect > 0.000001 { self.aspect } else { aspect }
  if self.ortho {
    let hh = self.ortho_height * 0.5
    let hw = hh * a
    mat4_ortho(-hw, hw, -hh, hh, self.near, self.far)
  } else {
    mat4_perspective(self.fov_y, a, self.near, self.far)
  }
}

/// view-projection = projection * view。
pub fn Camera::view_proj(self : Camera, aspect : Float) -> Mat4 {
  mat4_mul(self.projection(aspect), self.view())
}

/// 便捷：按视口自动算 aspect 的投影矩阵。
pub fn Camera::projection_for(self : Camera, vp : @render.Viewport) -> Mat4 {
  let aspect : Float = if vp.h > 0 {
    Float::from_int(vp.w) / Float::from_int(vp.h)
  } else {
    1.0
  }
  self.projection(aspect)
}

/// 动画辅助：绕 Y 轴匀速旋转角度（t 秒，speed 度/秒）。
pub fn anim_spin(t : Float, speed_deg : Float) -> Float {
  t * speed_deg
}

/// 动画辅助：正弦摆动（t 秒，amp 度，freq Hz，phase 度）。
pub fn anim_sway(t : Float, amp_deg : Float, freq_hz : Float, phase_deg : Float) -> Float {
  amp_deg * @math.sinf(t * freq_hz * 6.283185307179586 + phase_deg * 0.017453292519943295)
}

/// 动画辅助：轨道相机随时间环绕（返回相机；yaw/pitch 可叠加）。
pub fn orbit_camera_animated(
  target : Vec3,
  distance : Float,
  yaw0_deg : Float,
  yaw_speed_deg : Float,
  pitch_deg : Float,
  t : Float,
  fov_y : Float,
) -> Camera {
  Camera::orbit(target, distance, yaw0_deg + yaw_speed_deg * t, pitch_deg, fov_y)
}
