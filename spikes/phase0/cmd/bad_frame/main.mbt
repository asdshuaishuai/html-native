// Host frame-validation probe: deliberately sends invalid frame.present calls
// and expects negative return codes (-5 size / -6 viewport); never presents a
// valid frame, so the host must exit with code 3 and write no image.

#unsafe_skip_stub_check
#borrow(buf)
fn host_present(width : Int32, height : Int32, buf : FixedArray[Byte], len : Int32) -> Int32 =
  "hn:os/frame" "present"

#unsafe_skip_stub_check
fn host_width() -> Int32 = "hn:os/app" "width"

#unsafe_skip_stub_check
fn host_height() -> Int32 = "hn:os/app" "height"

#unsafe_skip_stub_check
#borrow(buf)
fn host_log(buf : FixedArray[Byte], len : Int32) -> Unit = "hn:os/diag" "log"

fn log(s : String) -> Unit {
  let b = @utf8.encode(s)
  let a = FixedArray::make(b.length(), b'\x00')
  a.blit_from_bytes(0, b, 0, b.length())
  host_log(a, a.length())
}

fn main {
  let w = host_width()
  let h = host_height()
  let small = FixedArray::make(64, b'\x00')
  log("bad_frame: viewport=" + w.to_string() + "x" + h.to_string())
  // 1. right length, wrong dimensions (16x16 vs viewport) -> -6
  let r1 = host_present(16, 16, small, 16 * 16 * 4)
  log("bad_frame: present(16,16) rc=" + r1.to_string())
  // 2. rgba_len != w*h*4 -> -5
  let r2 = host_present(w, h, small, 100)
  log("bad_frame: present(w,h,len=100) rc=" + r2.to_string())
  // 3. zero dimensions -> -5
  let r3 = host_present(0, 0, small, 0)
  log("bad_frame: present(0,0) rc=" + r3.to_string())
  log("bad_frame: done (no valid frame presented)")
}
