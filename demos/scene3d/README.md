# M4 场景/OBJ 演示（hn-scene + hn-mesh src=*.obj）

`demos/scene3d/scene.html`：`<hn-scene>` 内 `<hn-mesh src="cube.obj" color="#7fd0c0" hn-spin="30" wireframe />`。`cube.obj` 为简单立方体（6 个四边形面）；引擎从 app_root 读取 OBJ（`hn:os/app.asset`），`@scene.Mesh::from_obj` 解析，按包围盒自动居中/缩放，透视相机 + 默认三点棚光 + 深度缓冲 + 线框，`hn-spin` 驱动自旋（动画缓存）。截图：`screenshots/scene.png`。

`geo.html`：`<hn-mesh geo="sphere">` + `<hn-light type="ambient|directional">` + `camera/target/fov`；截图 `screenshots/geo.png`。

复现：
```
./host/build/hn-host --page demos/scene3d/scene.html --app-root demos/scene3d \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out demos/scene3d/screenshots/scene.png --width 640 --height 420
```
已知：默认相机 eye (0,1.2,3.2)/target 原点/fov 45，可用 `camera/target/fov` 或 `<hn-camera>` 覆盖；`<hn-light>`（ambient/directional）驱动场景灯光；OBJ 仅支持 v/f（无纹理/材质/法线；法线自动计算）；`hn-mesh src` 若为 `.obj` 走场景路径，否则仍走图片/立方体/图像网格旧路径；通用 CSS 3D DOM 变换（perspective/rotate/translate 任意元素 + 深度排序）仍未接入。
