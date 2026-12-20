// engine/render/gif.mbt — GIF87a/89a 首帧解码（LZW + 全局/局部色表 + 透明色 + interlace）。
// 只取第一帧（动画帧/时钟驱动未做）；作为 Image 参与现有绘制/object-fit 链路。

fn gif_u8(b : Bytes, o : Int) -> Int {
  if o < 0 || o >= b.length() { 0 } else { b[o].to_int() & 0xFF }
}

fn gif_u16(b : Bytes, o : Int) -> Int {
  gif_u8(b, o) | (gif_u8(b, o + 1) << 8)
}

fn gif_read_blocks(b : Bytes, pos : Int) -> (Array[Byte], Int) {
  let out : Array[Byte] = []
  let mut p = pos
  while p < b.length() {
    let n = gif_u8(b, p)
    p += 1
    if n == 0 { break }
    let mut i = 0
    while i < n && p < b.length() {
      out.push(b[p])
      p += 1
      i += 1
    }
  }
  (out, p)
}

fn gif_lzw(data : Array[Byte], min_code : Int, expected : Int) -> Array[Int] {
  let out : Array[Int] = []
  if min_code < 2 || min_code > 11 { return out }
  let clear = 1 << min_code
  let endc = clear + 1
  let prefix : FixedArray[Int] = FixedArray::make(4096, 0)
  let suffix : FixedArray[Int] = FixedArray::make(4096, 0)
  let stack : FixedArray[Int] = FixedArray::make(4096, 0)
  let mut next = endc + 1
  let mut code_size = min_code + 1
  let mut prev = -1
  let mut bitpos = 0
  let total_bits = data.length() * 8
  let read_code : () -> Int = fn() {
    let mut v = 0
    let mut i = 0
    while i < code_size {
      let bp = bitpos + i
      let byte_i = bp / 8
      let bit = if byte_i < data.length() { (data[byte_i].to_int() >> (bp % 8)) & 1 } else { 0 }
      v = v | (bit << i)
      i += 1
    }
    bitpos += code_size
    v
  }
  let mut done = false
  while !done && bitpos + code_size <= total_bits {
    let code = read_code()
    if code == clear {
      next = endc + 1
      code_size = min_code + 1
      prev = -1
      continue
    }
    if code == endc { break }
    let mut cur = code
    let mut sp = 0
    if code >= next {
      if prev < 0 { break }
      stack[sp] = prev
      sp += 1
      cur = prev
    }
    while cur >= clear && cur < next && sp < 4096 {
      stack[sp] = suffix[cur]
      sp += 1
      cur = prefix[cur]
    }
    if cur >= 0 && cur < clear {
      stack[sp] = cur
      sp += 1
    }
    while sp > 0 {
      sp -= 1
      out.push(stack[sp])
      if out.length() >= expected { done = true; break }
    }
    if prev >= 0 && next < 4096 {
      prefix[next] = prev
      suffix[next] = stack[if sp > 0 { sp } else { 0 }]
      // suffix of new code = first symbol of current output: recompute from cur chain
      let mut first = code
      let mut gk = 0
      while first >= next && gk < 4096 {
        first = prefix[first]
        gk += 1
      }
      suffix[next] = if first < clear { first } else { 0 }
      next += 1
      if next == (1 << code_size) && code_size < 12 {
        code_size += 1
      }
    }
    prev = code
  }
  out
}

pub(all) struct GifAnim {
  width : Int
  height : Int
  frames : Array[Image]
  delays : Array[Int]
}

/// GIF 首帧 → Image；失败返回 None。
pub fn Image::from_gif(bytes : Bytes) -> Image? {
  match gif_anim(bytes) {
    Some(a) => if a.frames.length() > 0 { Some(a.frames[0]) } else { None }
    None => None
  }
}

/// GIF 全部帧（disposal 0/1/2/3、透明色、延迟；循环由调用方按时钟取模）。
pub fn gif_anim(bytes : Bytes) -> GifAnim? {
  if bytes.length() < 13 { return None }
  if bytes[0].to_int() != 0x47 || bytes[1].to_int() != 0x49 || bytes[2].to_int() != 0x46 { return None }
  if bytes[3].to_int() != 0x38 || (bytes[4].to_int() != 0x37 && bytes[4].to_int() != 0x39) || bytes[5].to_int() != 0x61 { return None }
  let sw = gif_u16(bytes, 6)
  let sh = gif_u16(bytes, 8)
  if sw <= 0 || sh <= 0 || sw > 8192 || sh > 8192 { return None }
  let packed = gif_u8(bytes, 10)
  let mut pos = 13
  let gct : Array[Byte] = []
  if (packed & 0x80) != 0 {
    let n = 3 * (1 << ((packed & 7) + 1))
    let mut i = 0
    while i < n && pos < bytes.length() {
      gct.push(bytes[pos])
      pos += 1
      i += 1
    }
  }
  let mut transparent = -1
  let mut canvas : FixedArray[Byte] = FixedArray::make(sw * sh * 4, b'\x00')
  let mut prev_canvas : FixedArray[Byte] = FixedArray::make(sw * sh * 4, b'\x00')
  let frames : Array[Image] = []
  let delays : Array[Int] = []
  let mut delay = 100
  let mut disposal = 0
  let mut fx0 = 0
  let mut fy0 = 0
  let mut fx1 = 0
  let mut fy1 = 0
  while pos < bytes.length() {
    let intro = gif_u8(bytes, pos)
    pos += 1
    if intro == 0x3B { break }
    if intro == 0x21 {
      if pos >= bytes.length() { break }
      let label = gif_u8(bytes, pos)
      pos += 1
      if label == 0xF9 && pos + 5 <= bytes.length() {
        let blk = gif_u8(bytes, pos)
        if blk >= 4 {
          let flags = gif_u8(bytes, pos + 1)
          disposal = (flags >> 2) & 7
          delay = gif_u16(bytes, pos + 2) * 10
          if delay <= 0 { delay = 100 }
          if (flags & 1) != 0 { transparent = gif_u8(bytes, pos + 4) } else { transparent = -1 }
        }
      }
      let (_, np) = gif_read_blocks(bytes, pos)
      pos = np
    } else if intro == 0x2C {
      if pos + 9 > bytes.length() { break }
      let left = gif_u16(bytes, pos)
      let top = gif_u16(bytes, pos + 2)
      let fw = gif_u16(bytes, pos + 4)
      let fh = gif_u16(bytes, pos + 6)
      let ipacked = gif_u8(bytes, pos + 8)
      fx0 = left; fy0 = top; fx1 = left + fw; fy1 = top + fh
      prev_canvas = canvas.copy()
      pos += 9
      let mut table = gct
      if (ipacked & 0x80) != 0 {
        let n = 3 * (1 << ((ipacked & 7) + 1))
        let lt : Array[Byte] = []
        let mut i = 0
        while i < n && pos < bytes.length() {
          lt.push(bytes[pos])
          pos += 1
          i += 1
        }
        table = lt
      }
      let interlaced = (ipacked & 0x40) != 0
      if pos >= bytes.length() { break }
      let min_code = gif_u8(bytes, pos)
      pos += 1
      let (data, np) = gif_read_blocks(bytes, pos)
      pos = np
      if fw <= 0 || fh <= 0 || table.length() < 3 { continue }
      let idx = gif_lzw(data, min_code, fw * fh)
      let row_order : Array[Int] = []
      if interlaced {
        let passes : Array[(Int, Int)] = [(0, 8), (4, 8), (2, 4), (1, 2)]
        for (start, step) in passes {
          let mut r = start
          while r < fh { row_order.push(r); r += step }
        }
      } else {
        let mut r = 0
        while r < fh { row_order.push(r); r += 1 }
      }
      let mut k = 0
      for row in row_order {
        let mut col = 0
        while col < fw && k < idx.length() {
          let ci = idx[k]
          k += 1
          if ci == transparent { col += 1; continue }
          if ci * 3 + 2 >= table.length() { col += 1; continue }
          let x = left + col
          let y = top + row
          if x >= 0 && x < sw && y >= 0 && y < sh {
            let o = (y * sw + x) * 4
            canvas[o] = table[ci * 3]
            canvas[o + 1] = table[ci * 3 + 1]
            canvas[o + 2] = table[ci * 3 + 2]
            canvas[o + 3] = b'\xFF'
          }
          col += 1
        }
      }
      // 记录本帧（当前 canvas 快照）
      frames.push({ width: sw, height: sh, pixels: canvas.copy() })
      delays.push(delay)
      // disposal：2 = 清空帧矩形；3 = 恢复上一帧；0/1 保留
      if disposal == 2 {
        let mut yy = fy0.max(0)
        while yy < fy1.min(sh) {
          let mut xx = fx0.max(0)
          while xx < fx1.min(sw) {
            let o = (yy * sw + xx) * 4
            canvas[o] = b'\x00'
            canvas[o + 1] = b'\x00'
            canvas[o + 2] = b'\x00'
            canvas[o + 3] = b'\x00'
            xx += 1
          }
          yy += 1
        }
      } else if disposal == 3 {
        canvas = prev_canvas.copy()
      }
    } else {
      break
    }
  }
  if frames.length() == 0 { return None }
  Some({ width: sw, height: sh, frames, delays })
}
