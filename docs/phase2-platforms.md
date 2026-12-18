# M4 平台路径：stub 构建验证（2026-12-19）

> 诚实状态：**Linux/Windows 真宿主未实现/未实测**；本轮只验证「非 macOS 可移植路径」能在本机以 stub 后端编译并 headless 渲染。

## 已验证
- `HN_FORCE_STUB=1 host/build.sh --no-mb`（Darwin 上强制 `hn_window_stub.c` + `hn_text_stub.c`，不链接 Cocoa/CoreText，跳过 MoonBit native host）：编译通过（host 22.65 MB）。
- stub host 渲染 `examples/inline-flow.html`（700×340）：`engine: elements=19 paint_ms=3`，rc=0，PNG 输出成功；文本走 8×12 位图回退（CJK 无字形，仅验证管线不崩）；`window.open` 走 stub（headless）。
- 正常 host 重新 `host/build.sh` 恢复（C + MoonBit host，Cocoa/CoreText/文本/网络/daemon 子集）。

## 未实现/未验证
- **Linux**：无 X11/Wayland 窗口后端（`hn_window_stub.c` 仅 headless）；无系统文本后端（`hn_text_stub.c` 位图回退）；未在 Linux 构建/运行（wasmtime/libpng 依赖需系统包；MoonBit native host `moon.pkg` 硬编码 Homebrew/Cocoa，不可用）。
- **Windows**：无 Win32 窗口/文本后端；未构建/运行。
- **GPU**：`hn:os/gpu`（Metal/GL/D3D）未做；headless 仍软光栅。
- 平台测试矩阵/CI 未建立；stub 构建只证明 POSIX 主机代码（socket/poll/statfs/daemon）与 engine wasm 可分离于 macOS framework 编译。

## 复现
```
HN_FORCE_STUB=1 host/build.sh --no-mb
./host/build/hn-host --page examples/inline-flow.html --app-root examples \
  --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm \
  --out /tmp/stub_inline.png --width 700 --height 340
host/build.sh   # 恢复 macOS 正常 host（C + MoonBit）
```
