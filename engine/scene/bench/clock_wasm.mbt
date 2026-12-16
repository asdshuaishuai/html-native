// wasm 单调时钟（WASI preview1 `clock_time_get`；bench 驱动用；仅 wasm 目标）。
// 仅用于 bench 可执行包，不进入引擎库 `hn/engine/scene`（引擎库不含额外 WASI import）。
#borrow(out)
#unsafe_skip_stub_check
fn wasi_clock_time_get(id : Int, precision : Int64, out : FixedArray[Byte]) -> Int = "wasi_snapshot_preview1" "clock_time_get"

pub fn bench_target() -> String {
  "wasm-wasi"
}

/// 单调时钟纳秒（WASI CLOCK_MONOTONIC=1；返回 u64 纳秒时间戳）。
pub fn now_ns() -> Int64 {
  let buf : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  let _ = wasi_clock_time_get(1, 0L, buf)
  read_u64_le(buf, 0)
}

fn read_u64_le(buf : FixedArray[Byte], off : Int) -> Int64 {
  let mut v : Int64 = 0L
  let mut i = 0
  while i < 8 {
    v = v | (buf[off + i].to_int64() << (8 * i))
    i += 1
  }
  v
}
