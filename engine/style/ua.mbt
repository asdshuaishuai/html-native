// engine/style — UA 缺省样式表
//
// 与 C99 引擎 UA_CSS 对齐（hn_style.c:14-82），保证无脚本示例的盒/文本缺省观感
// 一致；作者 CSS 按正常级联覆盖。UA 规则以最低来源优先级参与级联
// （origin=0，正文 origin=1；inline style 以更高 specificity 参与）。
//
// 注意：UA 里的无单位长度（`padding: 5 14` / `margin: 0 0 12` / `border: 1 solid`）
// 是 hn/C99 兼容写法，按 px 处理（见 CSS 支持矩阵）。

pub fn ua_css() -> String {
  "head, title, base, link, meta, style, script, noscript { display: none; }\n" +
  "template { display: none; }\n" +
  "b, strong, i, em, span, a, code, small, u, s, sub, sup, label, br, em { display: inline; }\n" +
  "abbr, cite, q, dfn, var, samp, bdi, bdo, ins, mark, time, output, big, data, nobr { display: inline; }\n" +
  "input, button, textarea, img, video, audio, select, canvas, meter, progress { display: inline-block; }\n" +
  "progress { width: 200; height: 14; box-sizing: border-box; }\n" +
  "input[type=range] { width: 160; height: 20; box-sizing: border-box; }\n" +
  "select { width: 160; height: 26; padding: 3 6; border: 1 solid rgba(127,127,127,0.4); border-radius: 9; background: rgba(127,127,127,0.10); cursor: pointer; box-sizing: border-box; }\n" +
  "input { width: 170; height: 24; padding: 3 6; border: 1 solid rgba(127,127,127,0.4); border-radius: 8; background: rgba(127,127,127,0.10); box-sizing: border-box; }\n" +
  "textarea { width: 200; height: 60; padding: 3 6; border: 1 solid rgba(127,127,127,0.4); border-radius: 8; background: rgba(127,127,127,0.10); box-sizing: border-box; }\n" +
  "b, strong { font-weight: 700; } i, em, var, dfn, cite { font-style: italic; }\n" +
  "blockquote { margin: 12 0; padding: 2 0 2 12; border-left: 3 solid rgba(127,127,127,0.4); }\n" +
  "figure { margin: 12 0; }\n" +
  "figcaption { margin: 4 0; }\n" +
  "summary { display: block; cursor: pointer; }\n" +
  "details, main, section, article, aside, header, footer, nav, address, fieldset, hgroup { display: block; }\n" +
  "center { display: block; text-align: center; }\n" +
  "dt { font-weight: 700; }\n" +
  "dd { margin: 0 0 4 26; }\n" +
  "mark { background: rgba(255,220,0,0.55); }\n" +
  "ins { text-decoration: underline; }\n" +
  "h1 { font-size: 32; font-weight: 700; margin: 21 0 7; }\n" +
  "h2 { font-size: 24; font-weight: 700; margin: 20 0 6; }\n" +
  "h3 { font-size: 20; font-weight: 700; margin: 18 0 5; }\n" +
  "h4, h5, h6 { font-size: 17; font-weight: 700; margin: 16 0 4; }\n" +
  "p { margin: 0 0 12; }\n" +
  "body { margin: 8; }\n" +
  "button { text-align: center; cursor: pointer; background: rgba(127,127,127,0.14); border: 1 solid rgba(127,127,127,0.4); border-radius: 9; padding: 5 14; }\n" +
  "ul, ol { margin: 8 0; padding: 4 0 4 26; }\n" +
  "li { display: block; margin: 2 0; }\n" +
  "a { color: #0969da; text-decoration: underline; }\n" +
  "u { text-decoration: underline; }\n" +
  "s, strike, del { text-decoration: line-through; }\n" +
  "hr { display: block; border: 1 solid #c8c8c8; height: 0; margin: 10 0; }\n" +
  "code, pre, kbd, samp, tt { font-family: monospace; }\n" +
  "pre { margin: 10 0; }\n" +
  "pre code { display: block; white-space: pre; padding: 9 11; border-radius: 6; background: rgba(127,127,127,0.14); }\n" +
  "pre code span { display: inline; white-space: pre; }\n" +
  "table { display: block; margin: 10 0; }\n" +
  "tr { display: flex; }\n" +
  "th, td { flex: 1 1 0; padding: 5 9; border: 1 solid rgba(127,127,127,0.28); }\n" +
  "th { font-weight: 700; }\n" +
  "input:disabled, textarea:disabled, button:disabled { opacity: 0.45; }\n" +
  "dialog { display: block; width: 320px; margin: 20px; padding: 16px; border-radius: 10px; border: 1px solid #4f7cff; background: #1b2438; color: #f0f4ff; }\n"
}
