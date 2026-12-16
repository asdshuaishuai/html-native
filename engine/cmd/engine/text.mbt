/// 轻量 ASCII 位图文本（8x12，scale 支持）。中文/复杂文本在 Phase 1 走 hn:os/text 或 wasm 文本栈；
/// 伪 3D 样张里的大字/中文由图片资产承担，DOM 标签用此位图字体。
/// 依赖 bitmap_font.mbt（generated）。

pub fn text_width(text : String, scale : Int) -> Int {
  let mut n = 0
  for _ch in text {
    n += 1
  }
  n * FONT_W * scale
}

pub fn text_height(scale : Int) -> Int {
  FONT_H * scale
}

pub fn draw_text(
  canvas : @render.Canvas,
  x : Int,
  y : Int,
  text : String,
  color : @render.Color,
  scale : Int,
) -> Unit {
  let s = if scale < 1 { 1 } else { scale }
  let mut pen = x
  for ch in text {
    let code = ch.to_int()
    let idx = code - FONT_FIRST
    if idx >= 0 && idx <= FONT_LAST - FONT_FIRST {
      let base = idx * FONT_H
      for gy = 0; gy < FONT_H; gy = gy + 1 {
        let bits = glyphs[base + gy].to_int()
        if bits != 0 {
          for gx = 0; gx < FONT_W; gx = gx + 1 {
            if ((bits >> (7 - gx)) & 1) != 0 {
              canvas.fill_rect(pen + gx * s, y + gy * s, s, s, color)
            }
          }
        }
      }
    }
    pen += FONT_W * s
  }
}

/// 位图字体缩放：font-size(px) → 字形 scale（12px 高基准；14/13/12 → 1，22/26 → 2，38 → 3）。
pub fn font_scale(font_size : Int) -> Int {
  let fs = if font_size < 1 { 1 } else { font_size }
  let s = (fs + 6) / 12
  if s < 1 { 1 } else { s }
}

/// 布局/绘制共用的文本度量：返回 (宽, 高) px。
pub fn measure_text(text : String, font_size : Int) -> (Int, Int) {
  let s = font_scale(font_size)
  (text_width(text, s), FONT_H * s)
}
