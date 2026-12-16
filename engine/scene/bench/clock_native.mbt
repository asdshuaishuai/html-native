// native 单调时钟（bench 驱动用；仅 native 目标）。
#borrow(tp)
extern "C" fn clock_gettime(clk_id : Int, tp : FixedArray[Byte]) -> Int = "clock_gettime"

pub fn bench_target() -> String {
  "native"
}

/// 单调时钟纳秒（CLOCK_MONOTONIC=6 on macOS；Linux 亦为 1？此文件在 macOS 验证）。
pub fn now_ns() -> Int64 {
  let buf : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  let _ = clock_gettime(6, buf)
  let sec = read_u64_le(buf, 0)
  let nsec = read_u64_le(buf, 8)
  sec * 1000000000L + nsec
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
