# M4 片段报告：`<hn-scene>` + OBJ 网格

> 分支 `feat/moonbit-wasm-engine` · 2026-12-18。M4 首个可交付切片；M4 其余项见 §3。

## 1. 已实现
- `paint.mbt` 的 `paint_scene` 新增：`<hn-mesh src="*.obj">`（同时支持在 `<hn-scene>` 上或子 `<hn-mesh>` 的 `src`/`color`）：
  - `load_asset(src)` 读取 OBJ（app_root 相对；host `hn:os/app.asset`）→ `@scene.Mesh::from_obj`（已有 v/f 解析器）；
  - 包围盒自动居中 + 等比缩放到最长边 ≈2；
  - 透视相机 `Camera::perspective(eye=(0,1.2,3.2), target=0, fov=45, near=.1, far=100)`；根 `rotate`（x,y,z）与 `hn-spin`/`hn-spin-x`（deg/s，动画缓存）叠加；
  - `Material::new(color)`（`color` 解析 CSS 颜色，默认 #7fd0c0）；默认 studio 光；`wireframe` 属性；背景 `background` attr / CSS background-color（缺省 #0B1024）；`render_scene` 负责深度/裁剪/软光栅；
  - `render_component_cached` 缓存 key 含 src/box/旋转/spin/线框/颜色/背景；有 `hn-spin*` 时按动画帧渲染。
- 非 `.obj` 的 `src` 保持原路径（`get_image` → PPM/PNG；伪 3D cube/图像网格不变）。
- **内置几何 + 相机/灯光属性（M4 追加）**：`<hn-mesh geo="sphere|cylinder|plane|box">` 走通用场景（`Mesh::sphere/cylinder/plane/box`）；`<hn-scene camera="x y z" target="x y z" fov="45">` 或子 `<hn-camera pos="…" target="…" fov="…">` 控制透视相机；子 `<hn-light type="ambient" intensity="…">` 与 `<hn-light type="directional" dir="x y z" intensity="…">` 驱动场景光照（有 directional 时清空默认棚光并按 ambient/dir 重建；无灯光时保持 studio）；`color` 可设在 hn-scene 或 hn-mesh；`hn-spin`/`hn-spin-x` 仍生效。OBJ 路径同样使用 `camera/target/fov` 与 `hn-light` 属性（与内置几何统一；默认值仍为 eye (0,1.2,3.2)/target 0/fov 45/studio 光）。
- Demo：`demos/scene3d/{scene.html,cube.obj,geo.html,README.md,screenshots/{scene,geo}.png}`；headless 渲染 640×420 成功（scene：OBJ 线框立方体；geo：球体 + 三点光/相机，截图可见明暗球体）。

## 2. 验证
| 项 | 结果 |
|---|---|
| `demos/scene3d/scene.html` headless | 渲染成功；OBJ 网格/线框/背景正确出图（见截图） |
| `cd engine && moon test --target native` | 103/103（未改动 scene 测试） |
| `spikes/window/run_e2e.sh --no-build` | 146/146 + 114/114（M1 伪 3D/场景旧路径无回归） |

## 3. M4 剩余（未完成）
- **通用 CSS 3D DOM 变换**：基础已接入（见 `docs/phase2-css3d.md`）；3D 命中/深度排序/`preserve-3d`/父级透视传递/动画变换仍待做。
- **性能 60fps**：当前 hover 稳态 ~45ms/帧、bench ~30ms/帧（M2 数据）；需组件缓存/脏区/更快的 rrect/阴影/文本缓存；2000 卡压力门。
- **平台**：Linux/Windows 薄宿主（window/text stub 已有骨架；未在平台实测）；`hn:os/gpu` Metal/GL/D3D 未做。
- **纯 wasm 文本栈**：当前仍 host `hn:os/text`（CoreText）；纯 wasm TTF/整形/光栅未做。
- **C99 切换门禁**：默认引擎切换、`.hnapp`/签名、C99 退役未做；对等报告仍有文本口径差异。
- **M3 剩余**：daemon/CLI JSON-lines 协议、manifest 全量权限（system/KV/clipboard/notify）、非阻塞网络/HTTPS、store 持久化、DOM 真删除/insert_before；见 `docs/phase1-network-agent.md` §5。
