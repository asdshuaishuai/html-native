// hn/engine/scene/bench — 3D 软光栅性能基准驱动（native + wasm 同一份源码）。
//
// 运行：
//   native（release 需 MOONBIT_ALLOCATOR=system，本机工具链缺 mimalloc 库）：
//     cd engine && MOONBIT_ALLOCATOR=system moon run --target native --release scene/bench
//   wasm（WASI + wasmtime；真实 wasm 口径）：
//     cd engine && moon build --target wasm --release scene/bench
//     wasmtime _build/wasm/release/build/scene/bench/bench.wasm
//
// 输出：每用例一行 `CASE|...`；驱动只计 `bench_frame` 稳态帧（warmup 不计），
// 资源创建/烘焙在 `bench_prepare` 中完成、不计时。详见 spikes/3d/BENCH.md。

fn pad2(v : Int) -> String {
  if v < 10 {
    "0" + v.to_string()
  } else {
    v.to_string()
  }
}

/// 两位小数（四舍五入）。
fn fmt2(x : Double) -> String {
  let neg = x < 0.0
  let a = if neg { -x } else { x }
  let scaled = (a * 100.0 + 0.5).to_int()
  let whole = scaled / 100
  let frac = scaled % 100
  let s = whole.to_string() + "." + pad2(frac)
  if neg {
    "-" + s
  } else {
    s
  }
}

fn main {
  let frames = 24
  let warmup = 2
  let target = bench_target()
  let count = @scene.bench_case_count()
  println("BENCH|target=" + target + "|frames=" + frames.to_string() + "|warmup=" + warmup.to_string() + "|cases=" + count.to_string())
  println("CASE|idx|name|res|tris|frames|total_ms|avg_ms|fps|shaded|covered")
  let mut idx = 0
  while idx < count {
    let runner = @scene.bench_prepare(idx)
    // warmup（不计时）
    let mut w = 0
    while w < warmup {
      let _ = @scene.bench_frame(runner, w)
      w += 1
    }
    // 计时循环：渲染 frames 帧（相位随帧推进）
    let t0 = now_ns()
    let mut last = @scene.bench_frame(runner, 0)
    let mut i = 1
    while i < frames {
      last = @scene.bench_frame(runner, i)
      i += 1
    }
    let t1 = now_ns()
    let total_ms = (t1 - t0).to_double() / 1000000.0
    let avg_ms = total_ms / frames.to_double()
    let fps = if avg_ms > 0.0 { 1000.0 / avg_ms } else { 0.0 }
    let name = runner.name
    let res = runner.width.to_string() + "x" + runner.height.to_string()
    let line = "CASE|" +
      idx.to_string() +
      "|" +
      name +
      "|" +
      res +
      "|" +
      runner.tris.to_string() +
      "|" +
      frames.to_string() +
      "|" +
      fmt2(total_ms) +
      "|" +
      fmt2(avg_ms) +
      "|" +
      fmt2(fps) +
      "|" +
      last.pixels_shaded.to_string() +
      "|" +
      last.pixels_covered.to_string()
    println(line)
    idx += 1
  }
  println("DONE")
}
