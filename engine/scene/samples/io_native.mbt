// hn/engine/scene/samples — 原生侧文件 IO（仅 native；不进入引擎 wasm 包）。
// 用 libc open/read/close/write 读写 PPM 资产与样张。

#borrow(path)
extern "C" fn open(path : Bytes, flags : Int) -> Int = "open"
#borrow(buf)
extern "C" fn read(fd : Int, buf : FixedArray[Byte], len : Int) -> Int = "read"
#borrow(buf)
extern "C" fn write(fd : Int, buf : Bytes, len : Int) -> Int = "write"
extern "C" fn close(fd : Int) -> Int = "close"
#borrow(path)
extern "C" fn creat(path : Bytes, mode : Int) -> Int = "creat"

/// 读取整个文件为字节；失败返回空字节串。
pub fn read_file(path : String) -> Bytes {
  let p = @utf8.encode(path)
  let fd = open(p, 0)
  if fd < 0 {
    return Bytes::make(0, b'\x00')
  }
  let acc : Array[Byte] = []
  let chunk : FixedArray[Byte] = FixedArray::make(65536, b'\x00')
  let mut go = true
  while go {
    let n = read(fd, chunk, 65536)
    if n <= 0 {
      go = false
    } else {
      let mut i = 0
      while i < n {
        acc.push(chunk[i])
        i += 1
      }
    }
  }
  let _ = close(fd)
  Bytes::from_array(acc)
}

/// 写入整个字节串到文件；成功返回 true。
pub fn write_file(path : String, data : Bytes) -> Bool {
  let p = @utf8.encode(path)
  // 0644 = 420
  let fd = creat(p, 420)
  if fd < 0 {
    return false
  }
  let n = data.length()
  let w = write(fd, data, n)
  let _ = close(fd)
  w == n
}
