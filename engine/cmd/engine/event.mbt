// event.mbt — hn:os/event.next 事件包解码（ABI 见 engine/README.md）。
//
// 32B 头（小端）+ UTF-8 text：
//   i32 kind | f32 x | f32 y | f32 dx | f32 dy | i32 key | i32 mods | i32 text_len | text...
// 坐标：内容区 CSS px，左上原点，y 向下。

pub const EV_MOVE : Int = 1
pub const EV_DOWN : Int = 2
pub const EV_UP : Int = 3
pub const EV_SCROLL : Int = 4
pub const EV_KEY_DOWN : Int = 5
pub const EV_KEY_UP : Int = 6
pub const EV_TEXT : Int = 7
pub const EV_FOCUS_IN : Int = 8
pub const EV_FOCUS_OUT : Int = 9
pub const EV_RELOAD : Int = 11
pub const EV_INPUT_SET : Int = 13

pub(all) struct HnEvent {
  kind : Int
  x : Double
  y : Double
  dx : Double
  dy : Double
  key : Int
  mods : Int
  text : String
}

fn rd_u8(buf : FixedArray[Byte], o : Int) -> Int {
  buf[o].to_int() & 0xFF
}

fn rd_i32(buf : FixedArray[Byte], o : Int) -> Int {
  rd_u8(buf, o) | (rd_u8(buf, o + 1) << 8) | (rd_u8(buf, o + 2) << 16) | (rd_u8(buf, o + 3) << 24)
}

fn rd_f32(buf : FixedArray[Byte], o : Int) -> Double {
  Float::reinterpret_from_int(rd_i32(buf, o)).to_double()
}

/// 解码一个事件包；len < 32 或 text_len 越界返回 None。
pub fn decode_event(buf : FixedArray[Byte], len : Int) -> HnEvent? {
  if len < 32 {
    return None
  }
  let kind = rd_i32(buf, 0)
  let x = rd_f32(buf, 4)
  let y = rd_f32(buf, 8)
  let dx = rd_f32(buf, 12)
  let dy = rd_f32(buf, 16)
  let key = rd_i32(buf, 20)
  let mods = rd_i32(buf, 24)
  let mut text_len = rd_i32(buf, 28)
  if text_len < 0 {
    text_len = 0
  }
  if 32 + text_len > len {
    text_len = len - 32
  }
  let text = if text_len > 0 {
    let raw = buf[32:32 + text_len]
    @utf8.decode_lossy(Bytes::from_array(raw))
  } else {
    ""
  }
  Some({ kind, x, y, dx, dy, key, mods, text })
}
