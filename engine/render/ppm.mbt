// hn/engine/render — PPM (P6) 输出 + RGBA 字节导出（供宿主/样张/测试）。

/// 把 RGBA8 画布导出为 PPM P6 字节（丢弃 alpha，仅 RGB；用于样张/测试）。
/// 需要带 alpha 的像素数据时直接读 `canvas.pixels`（RGBA8 非预乘）。
pub fn Canvas::to_ppm(self : Canvas) -> Bytes {
  rgba_to_ppm(self.width, self.height, self.pixels)
}

/// 把图像导出为 PPM P6 字节。
pub fn Image::to_ppm(self : Image) -> Bytes {
  rgba_to_ppm(self.width, self.height, self.pixels)
}

/// 把 RGBA8 像素缓冲编码为 PPM P6。
pub fn rgba_to_ppm(width : Int, height : Int, pixels : FixedArray[Byte]) -> Bytes {
  let header = "P6\n" + width.to_string() + " " + height.to_string() + "\n255\n"
  let hb = @utf8.encode(header)
  let hlen = hb.length()
  let n = width * height
  let out : FixedArray[Byte] = FixedArray::make(hlen + n * 3, b'\x00')
  out.blit_from_bytes(0, hb, 0, hlen)
  let mut i = 0
  while i < n {
    let s = i * 4
    let d = hlen + i * 3
    out[d] = pixels[s]
    out[d + 1] = pixels[s + 1]
    out[d + 2] = pixels[s + 2]
    i += 1
  }
  Bytes::from_array(out)
}

/// 复制画布 RGBA8 字节（非预乘，行主序）。同 `Bytes::from_fixedarray(canvas.pixels)`。
pub fn Canvas::rgba_bytes(self : Canvas) -> Bytes {
  Bytes::from_array(self.pixels)
}

/// 内部：PPM 头扫描状态。
priv struct PpmScan {
  data : FixedArray[Byte]
  mut pos : Int
}

fn PpmScan::skip_ws(self : PpmScan) -> Unit {
  let n = self.data.length()
  let mut i = self.pos
  while i < n {
    let c = self.data[i].to_int()
    if c == 32 || c == 9 || c == 10 || c == 13 {
      i += 1
    } else if c == 35 {
      // '#' 注释到行尾
      while i < n && self.data[i].to_int() != 10 {
        i += 1
      }
    } else {
      break
    }
  }
  self.pos = i
}

fn PpmScan::read_int(self : PpmScan) -> Int {
  self.skip_ws()
  let n = self.data.length()
  let mut v = 0
  let mut any = false
  while self.pos < n {
    let c = self.data[self.pos].to_int()
    if c >= 48 && c <= 57 {
      v = v * 10 + (c - 48)
      any = true
      self.pos += 1
    } else {
      break
    }
  }
  if any {
    v
  } else {
    -1
  }
}

/// 解码 PPM P6（8-bit RGB）字节为 RGBA8 图像（alpha=255）。失败返回 None。
/// 纯 MoonBit 实现，可用于宿主/原生样例读取 `.ppm` 资产。
pub fn Image::from_ppm(bytes : Bytes) -> Image? {
  let data = bytes.to_fixedarray()
  let n = data.length()
  if n < 10 {
    return None
  }
  // magic "P6"
  if data[0].to_int() != 80 || data[1].to_int() != 54 {
    return None
  }
  let scan : PpmScan = { data, pos: 2 }
  let w = scan.read_int()
  let h = scan.read_int()
  let maxv = scan.read_int()
  if w <= 0 || h <= 0 || maxv != 255 {
    return None
  }
  // 跳过 maxval 后的单个空白
  if scan.pos < n {
    let c = data[scan.pos].to_int()
    if c == 13 && scan.pos + 1 < n && data[scan.pos + 1].to_int() == 10 {
      scan.pos += 2
    } else if c == 32 || c == 9 || c == 10 || c == 13 {
      scan.pos += 1
    }
  }
  let payload = n - scan.pos
  if payload < w * h * 3 {
    return None
  }
  let out : FixedArray[Byte] = FixedArray::make(w * h * 4, b'\x00')
  let mut i = 0
  let count = w * h
  while i < count {
    let s = scan.pos + i * 3
    let d = i * 4
    out[d] = data[s]
    out[d + 1] = data[s + 1]
    out[d + 2] = data[s + 2]
    out[d + 3] = b'\xFF'
    i += 1
  }
  Some({ width: w, height: h, pixels: out })
}
