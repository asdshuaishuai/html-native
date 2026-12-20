// engine/font/gsub.mbt — GSUB ligature substitution（liga/rlig；LookupType 4 / format 1）。
// 仅拉丁/常见连字；复杂脚本 shaping/BiDi 未实现。

pub(all) struct Ligature {
  glyph : Int
  comps : Array[Int]
}

fn gsub_ligature_table(b : Bytes, gsub_off : Int) -> Map[Int, Array[Ligature]] {
  let out : Map[Int, Array[Ligature]] = Map([])
  if gsub_off < 0 || gsub_off + 10 > b.length() { return out }
  let feat_list = gsub_off + u16(b, gsub_off + 6)
  let lookup_list = gsub_off + u16(b, gsub_off + 8)
  if feat_list + 2 > b.length() || lookup_list + 2 > b.length() { return out }
  let fcount = u16(b, feat_list)
  let liga_tag = tag('l', 'i', 'g', 'a')
  let rlig_tag = tag('r', 'l', 'i', 'g')
  let lookup_indices : Array[Int] = []
  let mut fi = 0
  while fi < fcount && feat_list + 2 + fi * 6 + 6 <= b.length() {
    let rec = feat_list + 2 + fi * 6
    let tg = tag_at(b, rec)
    if tg == liga_tag || tg == rlig_tag {
      let foff = feat_list + u16(b, rec + 4)
      if foff + 4 <= b.length() {
        let lc = u16(b, foff + 2)
        let mut li = 0
        while li < lc && foff + 4 + li * 2 + 2 <= b.length() {
          lookup_indices.push(u16(b, foff + 4 + li * 2))
          li += 1
        }
      }
    }
    fi += 1
  }
  let lcount = u16(b, lookup_list)
  for idx in lookup_indices {
    if idx >= lcount { continue }
    let loff = lookup_list + u16(b, lookup_list + 2 + idx * 2)
    if loff + 6 > b.length() { continue }
    if u16(b, loff) != 4 { continue }
    let scount = u16(b, loff + 4)
    let mut si = 0
    while si < scount && loff + 6 + si * 2 + 2 <= b.length() {
      let soff = loff + u16(b, loff + 6 + si * 2)
      if soff + 6 <= b.length() && u16(b, soff) == 1 {
        let cov = parse_coverage(b, soff + u16(b, soff + 2))
        let set_count = u16(b, soff + 4)
        let mut k = 0
        while k < set_count && k < cov.length() && soff + 6 + k * 2 + 2 <= b.length() {
          let set_off = soff + u16(b, soff + 6 + k * 2)
          if set_off + 2 <= b.length() {
            let lig_count = u16(b, set_off)
            let mut j = 0
            while j < lig_count && set_off + 2 + j * 2 + 2 <= b.length() {
              let loff2 = set_off + u16(b, set_off + 2 + j * 2)
              if loff2 + 4 <= b.length() {
                let lig_glyph = u16(b, loff2)
                let comp_count = u16(b, loff2 + 2)
                if comp_count >= 2 && loff2 + 4 + (comp_count - 1) * 2 <= b.length() {
                  let comps : Array[Int] = []
                  let mut c = 0
                  while c < comp_count - 1 {
                    comps.push(u16(b, loff2 + 4 + c * 2))
                    c += 1
                  }
                  let first = cov[k]
                  let lig : Ligature = { glyph: lig_glyph, comps }
                  match out.get(first) {
                    Some(arr) => arr.push(lig)
                    None => out.set(first, [lig])
                  }
                }
              }
              j += 1
            }
          }
          k += 1
        }
      }
      si += 1
    }
  }
  out
}

/// 连字替换：first + next 前缀匹配最长连字 → (ligGlyph, 消耗字形数)；无则 (0, 0)。
pub fn Font::ligature(self : Font, first : Int, next : Array[Int]) -> (Int, Int) {
  match self.gsub_lig.get(first) {
    Some(ligs) => {
      let mut best_g = 0
      let mut best_n = 0
      for lig in ligs {
        let need = lig.comps.length()
        if need > 0 && need <= next.length() && need + 1 > best_n {
          let mut ok = true
          let mut i = 0
          while i < need {
            if next[i] != lig.comps[i] { ok = false; break }
            i += 1
          }
          if ok {
            best_g = lig.glyph
            best_n = need + 1
          }
        }
      }
      (best_g, best_n)
    }
    None => (0, 0)
  }
}
