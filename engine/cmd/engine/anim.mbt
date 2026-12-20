// engine/cmd/engine/anim.mbt — @keyframes 最小采样（opacity + transform 数值插值；linear）。
// 仅处理 animation 的 name/duration/delay/iteration/direction；timing 以 linear 近似。

fn anim_opacity_of(tokens : Array[@css.Token]) -> Double? {
  let mut i = 0
  while i < tokens.length() {
    match tokens[i] {
      @css.Token::Number(v) => return Some(v.clamp(min=0.0, max=1.0))
      @css.Token::Percentage(v) => return Some((v / 100.0).clamp(min=0.0, max=1.0))
      _ => i += 1
    }
  }
  None
}

fn anim_transform_of(tokens : Array[@css.Token]) -> Array[@css.TransformFunc]? {
  let mut has = false
  for t in tokens {
    match t {
      @css.Token::Function(_) => has = true
      _ => ()
    }
  }
  if !has { return None }
  Some(@css.parse_transform_tokens(tokens))
}

fn anim_indep_of(tokens : Array[@css.Token]) -> Double? {
  let mut i = 0
  while i < tokens.length() {
    match tokens[i] {
      @css.Token::Number(v) => return Some(v)
      @css.Token::Dimension(v, _) => return Some(v)
      @css.Token::Percentage(v) => return Some(v / 100.0)
      _ => i += 1
    }
  }
  None
}

fn anim_indep_names() -> Array[String] {
  ["translate-x", "translate-y", "translate-z", "rotate", "rotate-x", "rotate-y", "scale", "scale-x", "scale-y", "skew-x", "skew-y"]
}

fn anim_lerp(a : Double, b : Double, t : Double) -> Double {
  a + (b - a) * t
}

fn anim_lerp_transform(a : Array[@css.TransformFunc], b : Array[@css.TransformFunc], t : Double) -> Array[@css.TransformFunc] {
  if a.length() != b.length() { return b }
  let out : Array[@css.TransformFunc] = []
  let mut i = 0
  while i < a.length() {
    let x = a[i]
    let y = b[i]
    let f = match (x, y) {
      (@css.TransformFunc::Rotate(p), @css.TransformFunc::Rotate(q)) => @css.TransformFunc::Rotate(anim_lerp(p, q, t))
      (@css.TransformFunc::RotateX(p), @css.TransformFunc::RotateX(q)) => @css.TransformFunc::RotateX(anim_lerp(p, q, t))
      (@css.TransformFunc::RotateY(p), @css.TransformFunc::RotateY(q)) => @css.TransformFunc::RotateY(anim_lerp(p, q, t))
      (@css.TransformFunc::RotateZ(p), @css.TransformFunc::RotateZ(q)) => @css.TransformFunc::RotateZ(anim_lerp(p, q, t))
      (@css.TransformFunc::Scale(ax, ay), @css.TransformFunc::Scale(bx, by)) => @css.TransformFunc::Scale(anim_lerp(ax, bx, t), anim_lerp(ay, by, t) )
      (@css.TransformFunc::ScaleX(ax), @css.TransformFunc::ScaleX(bx)) => @css.TransformFunc::ScaleX(anim_lerp(ax, bx, t))
      (@css.TransformFunc::ScaleY(ay), @css.TransformFunc::ScaleY(by)) => @css.TransformFunc::ScaleY(anim_lerp(ay, by, t))
      (@css.TransformFunc::Skew(ax, ay), @css.TransformFunc::Skew(bx, by)) => @css.TransformFunc::Skew(anim_lerp(ax, bx, t), anim_lerp(ay, by, t) )
      (@css.TransformFunc::SkewX(ax), @css.TransformFunc::SkewX(bx)) => @css.TransformFunc::SkewX(anim_lerp(ax, bx, t))
      (@css.TransformFunc::SkewY(ay), @css.TransformFunc::SkewY(by)) => @css.TransformFunc::SkewY(anim_lerp(ay, by, t))
      _ => y
    }
    out.push(f)
    i += 1
  }
  out
}

fn anim_sample(kf : @css.Keyframes, frac : Double) -> (Double?, Array[@css.TransformFunc]?, Map[String, Double]) {
  let steps = kf.steps
  let empty_map : Map[String, Double] = Map([])
  if steps.length() == 0 { return (None, None, empty_map) }
  // 按 offset 排序（简单插入排序；steps 通常很少）
  let sorted : Array[@css.KeyframeStop] = []
  for st in steps {
    let mut at = sorted.length()
    let mut i = 0
    while i < sorted.length() {
      if st.offset < sorted[i].offset { at = i; break }
      i += 1
    }
    sorted.insert(at, st)
  }
  let mut a = sorted[0]
  let mut b = sorted[sorted.length() - 1]
  let mut i = 0
  while i + 1 < sorted.length() {
    if frac >= sorted[i].offset && frac <= sorted[i + 1].offset {
      a = sorted[i]
      b = sorted[i + 1]
      break
    }
    i += 1
  }
  let span = b.offset - a.offset
  let local = if span > 0.0 { ((frac - a.offset) / span).clamp(min=0.0, max=1.0) } else { 1.0 }
  let mut oa : Double? = None
  let mut ob : Double? = None
  let mut ta : Array[@css.TransformFunc]? = None
  let mut tb : Array[@css.TransformFunc]? = None
  let ia : Map[String, Double] = Map([])
  let ib : Map[String, Double] = Map([])
  let names = anim_indep_names()
  for d in a.declarations {
    if d.name == "opacity" { oa = anim_opacity_of(d.value) }
    if d.name == "transform" { ta = anim_transform_of(d.value) }
    for nm in names {
      if d.name == nm {
        match anim_indep_of(d.value) { Some(v) => ia.set(nm, v); None => () }
      }
    }
  }
  for d in b.declarations {
    if d.name == "opacity" { ob = anim_opacity_of(d.value) }
    if d.name == "transform" { tb = anim_transform_of(d.value) }
    for nm in names {
      if d.name == nm {
        match anim_indep_of(d.value) { Some(v) => ib.set(nm, v); None => () }
      }
    }
  }
  let op = match (oa, ob) {
    (Some(x), Some(y)) => Some(anim_lerp(x, y, local))
    (Some(x), None) => Some(x)
    (None, Some(y)) => Some(y)
    _ => None
  }
  let tr = match (ta, tb) {
    (Some(x), Some(y)) => Some(anim_lerp_transform(x, y, local))
    (Some(x), None) => Some(x)
    (None, Some(y)) => Some(y)
    _ => None
  }
  let indep : Map[String, Double] = Map([])
  for nm in names {
    match (ia.get(nm), ib.get(nm)) {
      (Some(x), Some(y)) => indep.set(nm, anim_lerp(x, y, local))
      (Some(x), None) => indep.set(nm, x)
      (None, Some(y)) => indep.set(nm, y)
      _ => ()
    }
  }
  (op, tr, indep)
}

fn bezier_axis(p1 : Double, p2 : Double, t : Double) -> Double {
  let u = 1.0 - t
  3.0 * u * u * t * p1 + 3.0 * u * t * t * p2 + t * t * t
}

fn cubic_bezier(x1 : Double, y1 : Double, x2 : Double, y2 : Double, t : Double) -> Double {
  if t <= 0.0 { return 0.0 }
  if t >= 1.0 { return 1.0 }
  let mut lo = 0.0
  let mut hi = 1.0
  let mut s = t
  let mut i = 0
  while i < 20 {
    let x = bezier_axis(x1, x2, s)
    if x < t { lo = s } else { hi = s }
    s = (lo + hi) * 0.5
    i += 1
  }
  bezier_axis(y1, y2, s)
}

fn ease(t : Double, timing : String) -> Double {
  let v = t.clamp(min=0.0, max=1.0)
  if timing == "ease" { cubic_bezier(0.25, 0.1, 0.25, 1.0, v) }
  else if timing == "ease-in" { cubic_bezier(0.42, 0.0, 1.0, 1.0, v) }
  else if timing == "ease-out" { cubic_bezier(0.0, 0.0, 0.58, 1.0, v) }
  else if timing == "ease-in-out" { cubic_bezier(0.42, 0.0, 0.58, 1.0, v) }
  else { v }
}

let anim_logged : Ref[Bool] = { val: false }

fn apply_style_animations(doc : @dom.Document, styles : @style.ComputedStyles, anim_ms : Int64) -> Unit {
  for id in doc.elements() {
    match styles.get(id) {
      Some(cs) =>
        if cs.animations.length() > 0 {
          let a = cs.animations[0]
          match styles.get_keyframes(a.name) {
            Some(kf) => {
              let dur = if a.duration > 0.0 { a.duration } else { 1.0 }
              let delay = a.delay
              let t0 = anim_ms.to_double() - delay
              if t0 >= 0.0 {
                let mut iter = t0 / dur
                if a.iteration_count > 0.0 && iter >= a.iteration_count { iter = a.iteration_count - 0.0001 }
                let local_iter = iter - iter.floor()
                let mut frac = local_iter
                if a.direction == "alternate" || a.direction == "alternate-reverse" {
                  let k = iter.floor().to_int()
                  let alt = if a.direction == "alternate" { k % 2 == 1 } else { k % 2 == 0 }
                  if alt { frac = 1.0 - frac }
                } else if a.direction == "reverse" || a.direction == "reverse-alternate" {
                  frac = 1.0 - frac
                }
                let (op, tr, indep) = anim_sample(kf, ease(frac, a.timing))
                match op {
                  Some(v) => styles.set_opacity(id, v )
                  None => ()
                }
                match tr {
                  Some(t) => styles.set_transform(id, t)
                  None => ()
                }
                for (nm, v) in indep {
                  styles.set_independent(id, nm, v)
                }
                if !anim_logged.val {
                  anim_logged.val = true
                  log_str("anim: name=" + a.name + " opacity=" + op.to_string() + " transform=" + (tr is Some(_)).to_string())
                }
              }
            }
            None => ()
          }
        }
      None => ()
    }
  }
}

struct TransState {
  mut from_op : Double
  mut to_op : Double
  mut from_tr : Array[@css.TransformFunc]
  mut to_tr : Array[@css.TransformFunc]
  mut has_tr : Bool
  mut start : Int64
  mut dur : Double
  mut active : Bool
  mut last_op : Double
  mut last_tr : Array[@css.TransformFunc]
  mut timing : String
}

let trans_states : Map[Int, TransState] = Map([])
let trans_logged : Ref[Bool] = { val: false }

fn trans_dur_for(cs : @style.ComputedStyle, prop : String) -> Double {
  let mut d = 0.0
  for t in cs.transitions {
    if t.property == prop || t.property == "all" {
      if t.duration > d { d = t.duration }
    }
  }
  d
}

fn trans_timing_for(cs : @style.ComputedStyle) -> String {
  for t in cs.transitions {
    if t.property == "opacity" || t.property == "transform" || t.property == "all" {
      return t.timing
    }
  }
  "linear"
}

fn apply_style_transitions(doc : @dom.Document, styles : @style.ComputedStyles, anim_ms : Int64) -> Unit {
  for id in doc.elements() {
    match styles.get(id) {
      Some(cs) => {
        if cs.animations.length() > 0 { continue }
        if cs.transitions.length() == 0 {
          trans_states.remove(id)
          continue
        }
        let cur_tr = cs.transform
        match trans_states.get(id) {
          Some(st) => {
            // 目标是否变化（hover/class 改变导致 recompute 后的目标值）
            let op_changed = (cs.opacity - st.last_op).abs() > 0.0001
            let mut tr_changed = cur_tr.length() != st.last_tr.length()
            if !tr_changed {
              let mut i = 0
              while i < cur_tr.length() {
                if cur_tr[i].to_string() != st.last_tr[i].to_string() { tr_changed = true; break }
                i += 1
              }
            }
            if op_changed || tr_changed {
              // 从当前显示值重新开始
              let mut cur_op = st.to_op
              let mut cur_tr2 = st.to_tr
              if st.active {
                let t = ((anim_ms - st.start).to_double() / st.dur.max(1.0)).clamp(min=0.0, max=1.0)
                cur_op = anim_lerp(st.from_op, st.to_op, t)
                cur_tr2 = anim_lerp_transform(st.from_tr, st.to_tr, t)
              }
              st.from_op = cur_op
              st.from_tr = cur_tr2
              st.to_op = cs.opacity
              st.to_tr = cur_tr
              st.last_op = cs.opacity
              st.last_tr = cur_tr
              st.start = anim_ms
              st.dur = trans_dur_for(cs, "opacity").max(trans_dur_for(cs, "transform"))
              st.timing = trans_timing_for(cs)
              st.has_tr = cur_tr.length() > 0
              st.active = st.dur > 0.0
              log_str("transition: start from=" + cur_op.to_string() + " to=" + cs.opacity.to_string() + " dur=" + st.dur.to_string())
            }
            if st.active {
              let t = ease((anim_ms - st.start).to_double() / st.dur.max(1.0), st.timing)
              let op = anim_lerp(st.from_op, st.to_op, t)
              styles.set_opacity(id, op)
              if st.has_tr {
                styles.set_transform(id, anim_lerp_transform(st.from_tr, st.to_tr, t))
              }
              if !trans_logged.val {
                trans_logged.val = true
                log_str("transition: id=" + id.to_string() + " opacity=" + op.to_string() + " dur=" + st.dur.to_string())
              }
              if t >= 1.0 {
                st.active = false
              }
            }
          }
          None => {
            let st : TransState = {
              from_op: cs.opacity,
              to_op: cs.opacity,
              from_tr: cur_tr,
              to_tr: cur_tr,
              has_tr: cur_tr.length() > 0,
              start: anim_ms,
              dur: 0.0,
              active: false,
              last_op: cs.opacity,
              last_tr: cur_tr,
              timing: "linear",
            }
            trans_states.set(id, st)
          }
        }
      }
      None => ()
    }
  }
}
