// engine/layout/hit.mbt — 2D 命中测试（M1 hover / active / focus 用）
//
// 口径：
// - 输入坐标是内容区 CSS px（左上原点、y 向下），与 layout box 同口径。
// - 只命中元素；文本节点不单独命中（悬停文本命中其父元素）。
// - 按"后绘制在上"：子元素逆 DOM 序遍历，先命中者胜出（absolute/层叠以 DOM 序近似）。
// - 每个元素先做自身盒裁剪（overflow: hidden 时子树再收缩到盒内）；不处理 z-index/3D 投影/pointer-events
//   （M1 约定：pointer-events 参与 M2，3D 投影命中参与 M4）。
// - 无命中返回 -1；与 `@dom.NO_NODE` 同值。

fn tag_skipped(tag : String) -> Bool {
  tag == "head" || tag == "style" || tag == "script" || tag == "meta" || tag == "title" || tag == "link" || tag == "include"
}

fn in_rect(x : Int, y : Int, x0 : Int, y0 : Int, x1 : Int, y1 : Int) -> Bool {
  x >= x0 && x < x1 && y >= y0 && y < y1
}

fn hit_node(
  doc : @dom.Document,
  layout : Layout,
  node : Int,
  x : Int,
  y : Int,
  cx0 : Int,
  cy0 : Int,
  cx1 : Int,
  cy1 : Int,
  overflow_hidden : (Int) -> Bool,
) -> Int {
  if !doc.is_element(node) {
    return -1
  }
  let tag = doc.tag(node)
  if tag_skipped(tag) {
    return -1
  }
  let b = match layout.boxes.get(node) {
    Some(b) => b
    None =>
      if node == doc.body {
        // 测试/极端情况下 body 无盒：按视口处理
        { node, x: 0, y: 0, w: layout.viewport_w, h: layout.viewport_h }
      } else {
        // 纯 inline 元素无盒：用行内背景片段命中（取包含点的片段）。
        for ib in layout.inline_boxes {
          if ib.node == node && in_rect(x, y, ib.x, ib.y, ib.x + ib.w, ib.y + ib.h) {
            return node
          }
        }
        return -1
      }
  }
  // 当前元素自身必须在裁剪区内
  if !in_rect(x, y, cx0, cy0, cx1, cy1) {
    return -1
  }
  let mut nx0 = cx0
  let mut ny0 = cy0
  let mut nx1 = cx1
  let mut ny1 = cy1
  if overflow_hidden(node) {
    nx0 = nx0.max(b.x)
    ny0 = ny0.max(b.y)
    nx1 = nx1.min(b.x + b.w)
    ny1 = ny1.min(b.y + b.h)
    if nx0 >= nx1 || ny0 >= ny1 {
      return -1
    }
  }
  // 子元素逆序（后绘制在上）；子元素即便越出父盒，只要在统一裁剪区内仍可命中。
  let kids = doc.element_children(node)
  let mut i = kids.length() - 1
  while i >= 0 {
    let r = hit_node(doc, layout, kids[i], x, y, nx0, ny0, nx1, ny1, overflow_hidden)
    if r >= 0 {
      return r
    }
    i -= 1
  }
  if in_rect(x, y, b.x, b.y, b.x + b.w, b.y + b.h) {
    node
  } else {
    -1
  }
}

/// 命中测试：返回命中的最深元素 node id；无命中返回 -1。
/// `overflow_hidden(node)` 由调用方从 computed style 提供（`overflow: hidden|clip`）。
pub fn hit_test(
  doc : @dom.Document,
  layout : Layout,
  x : Int,
  y : Int,
  overflow_hidden : (Int) -> Bool,
) -> Int {
  if doc.body < 0 {
    return -1
  }
  hit_node(
    doc,
    layout,
    doc.body,
    x,
    y,
    0,
    0,
    layout.viewport_w,
    layout.viewport_h,
    overflow_hidden,
  )
}

/// 命中指定子树根（供 HTML-in-Canvas drawable 快照局部坐标命中，局部坐标原点为 (0,0)）。
pub fn hit_test_subtree(
  doc : @dom.Document,
  layout : Layout,
  root : Int,
  x : Int,
  y : Int,
  overflow_hidden : (Int) -> Bool,
) -> Int {
  if root < 0 || !doc.is_element(root) {
    return -1
  }
  hit_node(doc, layout, root, x, y, 0, 0, layout.viewport_w, layout.viewport_h, overflow_hidden)
}
