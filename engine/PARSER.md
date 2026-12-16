# engine/PARSER.md — HTML+CSS 超集解析 / 级联核心（dom / html / css / style）

> 状态：Phase 0/1 核心切片，自研实现（未 fork 外部包）；`cd engine && moon test ./dom ./html ./css ./style --target native` 全绿（33 tests）；
> `moon build ./dom ./html ./css ./style --target wasm --release` / `moon check --target wasm ./dom ./html ./css ./style` 0 errors。
> 维护者：parser-core。参考：C99 `hn_style.c`/`hn_css.c`/`hn_html.c` 的产品语义（UA 表、hn 扩展、`<include>` 语义）、
> WHATWG HTML / CSS Syntax L3 / Selectors L4 公开规范、以及只读参考包 `moonbit-community/html`、`mizchi/css`（仅对照算法/用例口径，**未复制源码**，不构成运行时依赖）。

## 1. 包与文件

| 包 | 文件 | 职责 |
|---|---|---|
| `hn/engine/dom` | `dom.mbt`, `serialize.mbt`, `dom_wbtest.mbt` | arena DOM（`Document`/`Node`/`Attr`）、查询、HTML 序列化、`dump()` |
| `hn/engine/html` | `tokenizer.mbt`, `entities.mbt`, `parser.mbt`, `include.mbt`, `manifest.mbt`, `extract.mbt`, `diag.mbt`, `html_wbtest.mbt` | HTML tokenizer + tree builder、命名/数字实体、`<include src>` 源码级展开、`<meta name="hn-*">` manifest、`<style>`/`<link>`/inline 提取、诊断 |
| `hn/engine/css` | `token.mbt`, `selector.mbt`, `value.mbt`, `media.mbt`, `parser.mbt`, `css_wbtest.mbt` | CSS tokenizer、选择器解析/specificity/匹配、值解析（长度/颜色/transform/shadow/filter/渐变/animation/transition）、媒体查询、样式表/`@keyframes`/内联声明解析 |
| `hn/engine/style` | `style.mbt`, `apply.mbt`, `ua.mbt`, `style_wbtest.mbt`, `bench_test.mbt` | 级联（UA/作者/内联/`!important`/specificity/顺序）、简写展开、继承/初始值、`--x`/`var()`、媒体过滤、伪类状态、`ComputedStyle`、键帧表；2000 卡基准 |

依赖方向：`dom ← html`；`dom ← css`；`dom + css + html ← style`。纯逻辑包，不 import `hn:os`/`@env`；`--target wasm` 可编译。

```bash
cd engine
moon test ./dom ./html ./css ./style --target native     # 33 tests（含 2000 卡基准打印）
moon check --target wasm ./dom ./html ./css ./style      # 0 errors
moon build ./dom ./html ./css ./style --target wasm --release
# 注：`moon test`（不带路径）会连带编译 cmd/engine（hn:os 在 native 不可用）；
#     或在 lead 的 cmd 包上按 target 配置规避。`moon bench`/`--release` native
#     在本机因工具链链接 libmimalloc 符号失败（dom 包同样失败，与本模块无关），
#     故基准用 debug native + `@env.now()` 实测（见 §8）。
```

## 2. 集成示例（最短路径）

```moonbit
// 包 import（engine/moon.pkg）
import {
  "hn/engine/dom" @dom,
  "hn/engine/html" @html,
  "hn/engine/css" @css,
  "hn/engine/style" @style,
}

// 1) 载入页面。loader 由宿主提供：输入已归一化、相对应用根的路径；返回源文本或 None。
//    base_dir = 页面所在目录（无目录传 ""）；include 相对**包含它的文件**目录解析。
let res = @html.parse_with_loader(page_source, fn(path) { host_read_file(path) }, base_dir="examples")
let doc = res.doc
// 诊断：res.diagnostics（include_* / duplicate_attr / stray_end_tag / script_not_executed ...）

// 2) 清单（窗口形态/标题/主题等）
let m = @html.manifest(doc)
// m.window_width / window_height / window_x / window_y / has_window / title / theme /
// transparent / frameless / draggable / shadow / click_through / surface / level /
// spaces / presence / reveal / applet / lifecycle / entries / m.get("hn-*")

// 3) 外链 CSS（可选）：<link rel="stylesheet" href="..."> 由宿主读取后按文档顺序给
let links = @html.stylesheet_links(doc)     // [{node_id, href, media, rel}]
let external_css : Array[String] = []        // 宿主按 links 读文本（示例略）
let env = @style.StyleEnv::new().with_viewport(960, 600)   // 视口影响媒体查询/rem/vw
let styles = @style.compute_page_styles(doc, external_css, env)  // 外链在前 → 内嵌 <style> → style 属性
// 没有外链时：@style.compute_document_styles(doc, env)

// 4) 按稳定 node id 取 computed style
let card = doc.elements_by_class("card")[0]
match styles.get(card) {
  Some(cs) => {
    // 布局/绘制/3D 直接读 cs 字段（见 §5）
    let display = cs.display           // @css.Display
    let bg = cs.background_image       // @css.BackgroundImage
    let tr = cs.transform              // Array[@css.TransformFunc]
  }
  None => ()                           // 文本/注释节点 → None
}

// 5) 交互状态重算（hover/active/focus 用 node id；祖先自动命中 :hover/:active/:focus-within）
let env2 = @style.StyleEnv::new()
  .with_viewport(960, 600)
  .with_hover(btn_id)
  .with_active(btn_id)
  .with_focus(input_id)
  .with_state(checkbox_id, @css.PseudoState::none().with_checked())   // 显式覆盖
  .with_dark(true)                                                    // prefers-color-scheme: dark
let styles2 = @style.compute_document_styles(doc, env2)

// 6) 动画/过渡：@keyframes 与 animation/transition 声明已解析保留
let kf = styles.get_keyframes("spin")    // @css.Keyframes? { name, steps: [{offset:0..1, declarations}] }
let anims = styles.get(card).unwrap().animations   // Array[@css.AnimationSpec]
let trans = styles.get(card).unwrap().transitions  // Array[@css.TransitionSpec]
```

> 说明：`compute_styles(doc, external_sheets, env)` 接受已解析的 `Array[@css.Stylesheet]`（外链在前）；`compute_document_styles` 只收集内嵌 `<style>`；两者都会叠加 inline `style` 并返回 `ComputedStyles { styles, node_count, diagnostics, keyframes }`。
> inline style 每次 compute 重新解析（无跨调用缓存），保证热更新/状态重算简单正确。

## 3. DOM（`@dom`）

- **节点 id = `doc.nodes` 下标**（`Int`，创建后稳定、不复用；DOM 为 append-only：解析、片段插入都只 append）。`@dom.NO_NODE = -1`。
- `doc.nodes[id]`：`kind`（`DocumentRoot/Doctype/Element/Text/Comment`）、`tag`、`attrs : Array[Attr]`（保序，name 小写）、`text`、`parent/first_child/last_child/prev_sibling/next_sibling/child_count`、`elem_index`（1-based 元素兄弟序号）、`elem_count`（元素子节点数，供 nth-child O(1)）。
- 入口：`doc.root`（0）、`doc.html`、`doc.head`、`doc.body`、`doc.doctype`（无则 `NO_NODE`）。
- 读取：`doc.tag(id)`、`doc.get_attr(id,name) -> String?`、`doc.attr(id,name) -> String`（缺省 `""`）、`doc.has_attr`、`doc.parent(id)`、`doc.first_child/last_child/next_sibling/prev_sibling`、`doc.children(id)`（全部子节点副本）、`doc.element_children(id)`、`doc.child_count(id)`、`doc.is_element/is_text/is_comment`、`doc.text_content(id)`。
- 查询：`doc.by_id("x") -> Int?`、`doc.elements_by_tag(tag)`、`doc.elements_by_class(cls)`、`doc.elements_by_attr(name)`、`doc.elements()`（文档序）。
- 序列化/调试：`doc.to_html()`、`doc.outer_html(id)`、`doc.inner_html(id)`、`doc.dump()`（带 id/标签/属性/文本的缩进树）。文本转义 `& < >`；属性转义 `& " < >`；空值属性序列化为布尔形式（`disabled`）；raw text 元素（style/script/xmp/iframe/noembed/noframes/plaintext）原样输出。
- 构造（供解析器/其它模块造节点）：`Document::new()`、`doc.create_element(tag, attrs)`、`doc.create_text`、`doc.create_comment`、`doc.create_doctype(name, public?, system?)`、`doc.append_child(parent, child)`、`doc.detach(child)`、`doc.append_text(parent, text)`（相邻文本自动合并）、`doc.set_attr/remove_attr`、`doc.set_html/head/body/doctype`（解析器用）、`@dom.attr(name, value)`、`@dom.has_class_token(class_attr, cls)`。
- 约束：无 `remove/insert_before`（v1 不需要）；若后续加入需重算 `elem_index/elem_count`。文档根 `DocumentRoot` 是节点 0，真实 `<html>` 是普通元素（作者 CSS `html` 命中真实元素；无 C99 的合成包裹根问题）。

## 4. HTML 超集（`@html`）

### API
| 函数 | 说明 |
|---|---|
| `parse(source) -> @dom.Document` | 不展开 include；`<include>` 作为空元素占位（不吞后续兄弟）；无 loader |
| `parse_with_loader(source, load, base_dir?="", max_depth?=8, max_files?=128) -> ParseResult` | 源码级展开 `<include src>` 后解析；`ParseResult { doc, diagnostics, included }` |
| `parse_with_options(source, ParseOptions { loader?, base_dir, max_include_depth, max_include_files })` | 同上（无 loader 时退化为 `parse`） |
| `parse_with_diagnostics(source) -> (Document, Array[Diagnostic])` | 基础解析 + 诊断 |
| `expand_includes(source, load, base_dir?="", max_depth?=8, max_files?=128) -> IncludeResult` | 纯文本展开：`{ text, files, errors }`（可单独用） |
| `manifest(doc) -> Manifest` | 解析全部 `<meta name="hn-*" content=...>` |
| `style_blocks(doc) -> Array[StyleBlock { node_id, text, media? }]` | `<style>` 文本（raw）与 media 属性 |
| `stylesheet_links(doc) -> Array[StyleLink { node_id, href, media?, rel }]` | `rel` 含 `stylesheet` 的 `<link>`（仅保留引用，不读文件） |
| `inline_styles(doc) -> Array[InlineStyle { node_id, style }]` | 带非空 `style` 属性的元素 |
| `tokenize(source) -> Array[Token]` / `tokenize_with_diagnostics` | Token：`StartTag/EndTag/Text/Comment/Doctype/Eof` |

### 解析行为（支持矩阵 → 详见 §7）
- **树构建**：始终产出 `<html><head></head><body></body></html>` 骨架；head 内容标签 `base/basefont/bgsound/link/meta/title/style/script/noscript/template/noframes` 在 body 开始前归 head（`after head` 阶段出现的元数据标签也归 head）；其它元素/非空白文本隐式开 body；`<head>` 之后即使没有 `<body>` 也隐式 body。
- **void**：area/base/br/col/embed/hr/img/input/link/meta/param/source/track/wbr/basefont/bgsound/frame/keygen。
- **自闭合**：自定义/未知标签（如 `<hn-mesh ... />`、`<hn-scene>` 不写闭合不行）的 `/>` 生效；标准非 void HTML 标签的 `/>` 按 HTML5 忽略（`<div/>` 仍打开）；raw 标签始终进入 raw 模式。
- **raw text / RCDATA**：`style/script/xmp/iframe/noembed/noframes/plaintext` 原样（不解析实体/标签）；`title/textarea` 为 RCDATA（解码实体、不解析标签），均到匹配 `</tag`（大小写不敏感，后接空白 `/` `>`）。`<script>` 保留内容并记一条 `script_not_executed`（v0.5 不执行 JS）。
- **实体**：数字十进制/十六进制（`&#65;`、`&#x1F600;`，容错缺分号、越界/代理区→U+FFFD）；命名实体常用集 ~170 个（`amp lt gt quot apos nbsp copy reg trade hellip mdash ndash laquo raquo lsquo rsquo ldquo rdquo larr/rarr/… plusmn times divide deg middot bull …`，见 `entities.mbt`）+ 少数 legacy 无分号（amp/lt/gt/quot/nbsp/copy/reg）；未知实体原样保留。**未收录完整 WHATWG 2,231 命名表**（缺口，可后续用脚本生成补齐）。
- **属性**：双引号/单引号/无引号/布尔；属性名小写；实体解码；重复属性保留第一个并诊断 `duplicate_attr`；无引号值在空白或 `>` 结束。
- **错误恢复**：未闭合标签（EOF 收尾）；`</tag>` 栈内匹配并弹出，其上格式化元素（`b/i/em/strong/a/...`）按序重建（简化 adoption agency：`<b><i>x</b>y</i>` → `<b><i>x</i></b><i>y</i>`）；p 被块级开始标签闭合；li/dt/dd/tr/td/th/option/optgroup/thead/tbody/tfoot 同类隐式闭合；h1-h6 不嵌套；a/button 不嵌套；未知/游离结束标签忽略并诊断 `stray_end_tag`；`</>`/`<!...>`/`<?...` 伪注释容错；嵌套深度上限 512（超限忽略并诊断 `max_depth`）。
- **doctype**：首个 doctype 记录（name + 可选 PUBLIC/SYSTEM）；后续忽略并诊断。注释保留为 Comment 节点。
- **hn 扩展**：`hn-*`/`hx-*` 属性原样保留在 DOM；`<hn-scene>/<hn-mesh>/<hn-light>/<hn-camera>/<include>` 等自定义标签保留（非标准标签按普通元素）；`<meta name="hn-*">` 经 `manifest()` 结构化；`<link rel=stylesheet>` 保留并可用 `stylesheet_links` 取出。
- **`<include src>`**：**解析前源码级展开**（与 C99 同口径）——被引内容与手写等价（元素/`<style>`/嵌套 include/hn 标签/`<meta>` 都自然生效），解析器对 include 零特例。`src` 相对**包含它的文件**目录；以 `/` 开头相对应用根；词法归一化 `// ./ ../`（`..` 不过根）。环检测（当前展开链，允许同一片段在兄弟位置重复 include）、深度上限（根=0，默认 8）、include 次数配额（默认 128）。失败替换为 `<!--include missing|cycle|too deep|budget: <src>-->` 注释并记诊断，不中断整页。注释内 `<include>` 不展开；无 `src` 的 include 整标签丢弃；未展开时（`parse` 无 loader）`<include>` 为空元素占位。`included` 列出成功加载的归一化路径（含嵌套）。
- **loader 回调**：`(path : String) -> String?`；`path` 已是归一化相对路径（相对 `base_dir`）。宿主按应用根读取即可；`base_dir` 传页面所在目录（如页面 `examples/include-demo.html` → `"examples"`）。
- **manifest 缺省**（对齐 C99 `hn_doc_manifest`）：`frameless=true`（hn-frameless="0" 才要系统标题栏）、`draggable=true`、`shadow=true`、`transparent=false`、`click_through=false`、`surface="window"`、`level="normal"`、`spaces=""`、`presence="auto"`、`reveal="paint"`；布尔值 `"false"`/`"0"` → false，其余（含空串）→ true；`hn-window` 解析 `"WxH"` / `"WxH@X,Y"`（整数像素；解析失败 → `has_window=false`）；`entries` 保留全部 `hn-*` (name, content) 原始对；`title/theme/applet/lifecycle` 缺省 `None`。

### 诊断（`Diagnostic { code, message, offset }`，offset 为源串 UTF-16 下标；include 展开后 offset 相对当前被展开源/已展开文本，非严格原文位置）
`duplicate_attr`、`unterminated_comment`、`unterminated_attr`、`unterminated_start_tag`、`unterminated_end_tag`、`bogus_comment`、`stray_end_tag`、`stray_doctype`、`max_depth`、`script_not_executed`、`include_missing`、`include_cycle`、`include_too_deep`、`include_budget`。解析不抛异常、不中断；诊断与 DOM 同时返回（`parse*` 的 `ParseResult.diagnostics`）。

## 5. CSSOM（`@css`）

### 解析 API
- `parse_stylesheet(source) -> Stylesheet { rules, keyframes, diagnostics }`
  - `Rule { selectors : Array[Selector], declarations : Array[Declaration], media : MediaCondition, order : Int }`（选择器组保留在同一条 rule；匹配时取命中选择器中的最高 specificity）
  - `Declaration { name, value : Array[Token], important : Bool }`（value 已去首个 `!important`；属性名小写，`--x` 保原样）
  - `Keyframes { name, steps : Array[KeyframeStop { offset : Double(0..1), declarations }] }`
- `parse_inline_style(source) -> Array[Declaration]`；`parse_inline_style_with_diagnostics`
- `tokenize(source) -> Array[Token]`、`tokens_to_string`、`strip_ws`、`split_top_commas`、`trim_ws`、`fmt_num`
- `parse_selector_list(source)`、`parse_selector(source)`、`selector_to_string`、`selector_specificity(sel)`、`Specificity::compare/to_string`
- `matches_selector(doc, node_id, sel, PseudoContext)`；`PseudoContext::new().with_hover(id).with_active(id).with_focus(id).with_states(map)`；`PseudoState::none().with_checked()/with_disabled()/with_enabled()/with_focus()/with_hover()/with_visited()`
- `Viewport::new(w,h).with_size/with_dark`、`matches_media(cond, viewport)`
- 值解析（供 lead/测试直接复用）：`parse_length(str)`、`parse_length_token(tok)`、`Length::to_px(LengthContext)` / `is_percent` / `unit_str`、`parse_color_from_string`、`parse_color_tokens`、`parse_transform(source)`、`parse_animation(source)`、`parse_transition(source)`、`parse_shadow_list`、`parse_filter_tokens`、`parse_background_tokens`；枚举 `to_string()`。

### 选择器支持
- 基础：类型标签、`*`、`.class`（大小写敏感）、`#id`（大小写敏感）、属性 `[a] [a=v] [a~=v] [a|=v] [a^=v] [a$=v] [a*=v]` + `i` 大小写不敏感标志。
- 组合：复合、后代（空格）、子代 `>`、相邻兄弟 `+`、通用兄弟 `~`、群组 `,`。
- 伪类：`:hover :active :focus :focus-visible :focus-within :checked :disabled :enabled :root :empty :first-child :last-child :only-child :first-of-type :last-of-type :nth-child(An+B) :nth-last-child(An+B) :not(...) :is(...) :where(...) :link :visited`。
- 语义：`:hover/:active` 命中目标元素及其祖先；`:focus` 仅焦点元素；`:focus-within` 焦点元素及其祖先；`:focus-visible` 近似 = 焦点；`:checked` 可由 DOM `checked`（或 option `selected`）推断；`:disabled` 由 `disabled` 属性；`:enabled` 为表单控件且未 disabled；`:link` 为 `a/area[href]`；`:visited` 仅显式 state 覆盖；`:root` 命中真实 `<html>`；`:empty` 无元素子节点且无非空文本；`:nth-child` 用缓存的 `elem_index/elem_count` O(1)；`:not/:is/:where` 参数为完整选择器列表。
- **不支持**：伪元素 `::before/::after`、命名空间 `ns|tag`、`:has()`、`:nth-of-type()`、`:lang()`、`:target` 等 → 含未知伪类/伪元素的选择器视为**无效**，整条规则跳过（记 `invalid_selector` 诊断）。`#a#b` 双 id 复合也视为无效。
- specificity：`(inline, ids, classes, types)`；`:not/:is` 取参数最大值；`:where` 为 0；`nth-*` 与其它伪类算 class；属性/类算 class；`:not` 本身不加 1。

### 语法制品
- tokenizer：ident/function/at-keyword/hash/string/url()/number/percentage/dimension/whitespace/标点/CDO/CDC/EOF；注释跳过（等价空白）；字符串转义（含 hex 转义）；`--custom` ident；数字含小数/指数；`2n+1` → `Dimension(2,"n")` + `Number(1)`（An+B 由字符串再解析）。
- 规则解析：`规则 { 声明; ... }`、`@media [query] { ... }`（可嵌套，条件合并为 `And`）、`@keyframes name { from|to|N% { ... } }`（支持 `-webkit-keyframes` 同义；步骤按偏移保留，不排序/不合并）；未知 at-rule（`@import/@charset/@font-face/@supports/@layer/@page/...`）块平衡跳过 + `skipped_at_rule` 诊断；非法选择器跳过整条规则；非法声明跳过（记 `invalid_declaration`）；未闭合块 `unclosed_block`；嵌套 CSS（CSS Nesting）不支持。
- 媒体查询：逗号 OR、`and` AND、`not` 取反、`only` 忽略；类型 `screen/all` 真、`print/speech/...` 假；特性 `width/min-width/max-width/height/min-height/max-height`（px/em/rem；media 里 em/rem 固定按 16px）、`orientation`、`prefers-color-scheme`、`aspect-ratio`（`a/b`）、`hover/pointer`（简化）；未知特性 → false；范围语法 `(width >= 600px)` 不支持。
- 值类型/解析（`value.mbt`）：
  - 长度：`px em rem % vw vh vmin vmax pt pc in cm mm ch ex` + 无单位（hn 兼容=px，`width: 236`、`translate-y: -8`）。
  - 颜色：`#rgb/#rgba/#rrggbb/#rrggbbaa`、`rgb()/rgba()`（逗号或空格+`/`）、`hsl()/hsla()`、~148 命名色 + `transparent` + `currentColor`。
  - `transform`：`translate/translateX/Y/Z/translate3d`、`scale/scaleX/Y/Z/scale3d`、`rotate/rotateX/Y/Z/rotate3d`、`skew/skewX/Y`、`perspective`、`matrix(6)`、`matrix3d(16)`、`Unknown(raw)`；角度统一 **deg**（rad/grad/turn 换算）；translate 保留 `Length`（百分比留给调用方按盒解析）；`scale(50%)` → 0.5；`rotate3d` 轴**不归一化**（原样 x,y,z,deg，矩阵转换时归一化即可）。
  - `box-shadow`/`text-shadow`：`offset_x offset_y blur? spread? color?` + `inset`（box-shadow）；逗号多阴影；`none` → []。
  - `filter`：`brightness contrast saturate grayscale invert sepia blur hue-rotate drop-shadow opacity` + `Unknown`。
  - `background` / `background-image`：`#hex/rgb()/hsl()/named`、`linear-gradient(angle|to side[, color [pos%]]...)`（角度 CSS 约定 0=向上、180=向下；位置归一到 0..1）、`radial-gradient(shape?, stops)`、`url(...)`、`none`；**单层背景**（`background` 同时扫描颜色+图片/渐变）；`background` 简写会重置未写的 `background-image` 为 none。
  - `animation` / `transition` 简写：多组逗号；`duration/delay`（s/ms → ms，四舍五入）、timing（关键字含 `cubic-bezier()/steps()/linear()` 原文）、iteration（`infinite` → -1）、direction、fill-mode、play-state；transition property/duration/delay/timing。
  - 常用关键字枚举：`Display/Position/BoxSizing/Overflow/Visibility/FlexDirection/FlexWrap/JustifyContent/AlignItems/TextAlign/WhiteSpace/TransformStyle/BackfaceVisibility/TextTransform/TextOverflow/TextDecoration/FontStyle/ObjectFit/ListStyle/Size`，均带 `to_string()`。

## 6. Style 级联（`@style`）

### 入口
```moonbit
StyleEnv::new()                       // viewport 1024x768, root_font_size 16, 无状态
  .with_viewport(w, h) .with_dark(bool)
  .with_hover(node) .with_active(node) .with_focus(node)
  .with_state(node, @css.PseudoState::none().with_checked())
compute_document_styles(doc, env)               // 内嵌 <style> + inline
compute_styles(doc, external_sheets, env)       // 外链 sheets → 内嵌 <style> → inline（inline 最高）
compute_page_styles(doc, ["css text"], env)     // 便捷
compute_document_styles_default(doc)            // 默认 env
styles.get(node_id) -> ComputedStyle?           // 非元素/越界 → None
styles.keyframes : Map[String, @css.Keyframes]
styles.get_keyframes("spin") -> @css.Keyframes?
styles.diagnostics : Array[@css.Diagnostic]     // 聚合外链 + 内嵌 <style> 解析诊断
```
- 级联顺序（低→高）：UA 规则（origin 0）→ 作者规则（origin 1，按表序+规则序）→ inline `style`；`!important` 压过普通（作者 `!important` 压过 inline 普通；inline `!important` 压过作者 `!important`）；同源同级按 specificity → 源码/声明顺序，后者胜。
- 规则索引：编译期按选择器最右复合的 `#id` / `.class` / `tag` / universal 建桶；每个元素只匹配相关桶；`@media` 在编译索引时按 `env.viewport` 过滤（不匹配规则不进索引）。`:hover/:active` 祖先匹配沿 DOM 链。
- **简写先展开为长写**再级联（顺序无关正确）：`margin`→`margin-{top,right,bottom,left}`、`padding` 同理、`gap`→`row-gap/column-gap`、`flex`→`flex-grow/shrink/basis`、`border`→4 边 `border-{side}-{width,style,color}`、`border-{top,right,bottom,left}`、`border-width/style/color`、`background`→`background-color/background-image`、`list-style`→`list-style-type`。因此 `margin: 0; margin-top: 8px` 与 `margin-top: 8px; margin: 0` 都正确；`border: ...; border-left-color: red`、`background-image: ...; background: ...` 同理。
- 值计算顺序：`font-size` 先行（em/% 依赖父字号）→ `color` → 边框（width/color/style，style none/hidden 使宽度 0，边框色缺省 currentColor）→ 其它属性 → animation/transition 长写。`em/rem/vw/vh/...` 在 computed 值里解析为 px；百分比保留。`line-height`: 数字=倍数、`%`=/100、px/em 换算为倍数（缺省 1.45）。
- 继承字段：`color`、`font_size`、`font_weight`、`font_style`、`font_family`、`line_height`、`letter_spacing`、`word_spacing`、`text_align`、`text_transform`、`white_space`、`visibility`、`cursor`、`list_style`、`opacity`（**C99 兼容，opacity 继承**：绘制端只按本节点 `opacity` 应用一次，不要再乘父级）、`custom`。其余非继承（每次从初始值开始）。
- `--x` 自定义属性：继承（父解析结果）；本元素同名覆盖；`var(--x)` / `var(--x, fallback)` 在解析值前做 token 级替换（fallback 可嵌套/含逗号/`var()`）；循环/缺失且无 fallback → 该声明 invalid 丢弃（回落继承/初始值）；自定义属性值本身也可引用其它变量（支持前向引用 `--x: var(--y); --y: 4px`，环检测、深度 ≤ 16）。`ComputedStyle.custom` 存解析后字符串（`get_custom("--x")`）。
- CSS-wide：`inherit`（继承属性：保留继承值）、`initial`（继承属性：重置初始值）、`unset`（继承属性=inherit，非继承=initial）；**非继承属性上的 `inherit` 近似为 unset（已知缺口）**；自定义属性上的 CSS-wide keyword 未特殊处理。
- 无效值：忽略该声明 → 回落到继承/初始值（不回退到更低优先级候选；CSS 规范上本应在解析期丢弃后由次高候选顶上，已知小差异）。
- 未识别属性：写入 `extra : Array[(String,String)]`（值文本，保留空白；`get_extra(name)`）；`background`/`gap` 等简写已消费不进 extra。
- UA 表：`ua.mbt` 对齐 C99 `UA_CSS`（display 缺省、head 隐藏、h1-h6/p/body/ul/ol 边距、a 颜色、button/select/input[type=range]/progress、pre code、table/tr/th/td、`:disabled opacity 0.45` 等）；作者 CSS 正常覆盖。`<hn-scene>/<hn-mesh>/<hn-label>` 等无 UA 规则 → 默认 `display:block`；如需 inline/尺寸由作者/内联 CSS 指定（showcase 里由容器 `.mesh-box/.scene-box` 定尺寸）。
- `<style media="...">`：style 块文本被包进 `@media <media> { ... }` 再解析（与规则媒体合并）。
- `<style>` 块顺序：external sheets（调用方顺序）→ 文档内 `<style>`（文档序）→ inline。`<link>`/`<style>` 严格文档交错顺序未保留（常见 link 在 head 前段时正确；已知缺口）。

### `ComputedStyle` 字段（按 node id 取；`styles.get(id)`）
> 约定：`Length` = `{ value : Double, unit : LengthUnit }`，computed 值中非百分比单位已转 px，故通常 `unit == Px` 或 `Percent`（`Length::to_px(ctx)` 仅对 px 直接用；百分比由 layout 按包含块解析）。`Color` = `{ r, g, b : Int(0..255), alpha : Double(0..1) }`，`Color::to_string()` → `#rrggbb` 或 `rgba(...)`。
>
> `Size` = `@css.Size::Auto | @css.Size::Length(@css.Length)`；`to_string()` 可读（`"auto"`/`"236px"`/`"50%"`）。

| 组 | 字段 | 类型 / 说明 |
|---|---|---|
| 盒 | `display` | `@css.Display`（`Block/Inline/InlineBlock/Flex/InlineFlex/Grid/InlineGrid/None/Contents/Table/TableRow/TableCell/ListItem/Other`） |
| | `position` | `@css.Position`（Static/Relative/Absolute/Fixed/Sticky） |
| | `box_sizing` | `BoxSizing`（ContentBox/BorderBox） |
| | `overflow` | `Overflow`（Visible/Hidden/Scroll/Auto/Clip） |
| | `visibility` | `Visibility`（Visible/Hidden/Collapse） |
| | `z_index` | Int |
| | `opacity` | Double（0..1；按 C99 继承） |
| | `width/height/min_width/max_width/min_height/max_height` | `Size` |
| | `margin` | `Array[Size]` [top,right,bottom,left]（可 Auto） |
| | `padding` | `Array[Length]` [top,right,bottom,left] |
| | `border_width` | `Array[Length]` [top,right,bottom,left]（px；border-style none/hidden → 0） |
| | `border_color` | `Array[Color]` [top,right,bottom,left]（缺省 currentColor） |
| | `border_radius` | `Length`（px 或 %） |
| | `top/right/bottom/left` | `Size`（Auto 或 px/%） |
| flex | `flex_direction` | `FlexDirection`（Row/RowReverse/Column/ColumnReverse） |
| | `flex_wrap` | `FlexWrap`（NoWrap/Wrap/WrapReverse） |
| | `justify_content` | `JustifyContent`（FlexStart/FlexEnd/Center/SpaceBetween/SpaceAround/SpaceEvenly） |
| | `align_items` | `AlignItems`（Stretch/FlexStart/FlexEnd/Center/Baseline） |
| | `align_self` | `AlignItems?`（None = 未设，用容器 `align_items`） |
| | `flex_grow` / `flex_shrink` | Double（缺省 0 / 1） |
| | `flex_basis` | `Size`（缺省 Auto；`flex:1` → 0px） |
| | `order` | Int |
| | `gap` / `row_gap` / `column_gap` | `Length`（`gap` = row gap；两值简写时 row/column 分别） |
| 文本 | `color` | `Color`（缺省黑；继承） |
| | `font_size` | Double px（em/% 相对父、rem 相对根；关键词支持；最小值 1） |
| | `font_weight` | Int（缺省 400；normal/bold；数值） |
| | `font_style` | `FontStyle`（Normal/Italic/Oblique） |
| | `font_family` | String（原文，缺省 `"system"`） |
| | `line_height` | Double 倍数（缺省 1.45） |
| | `letter_spacing` / `word_spacing` | Double px（缺省 0） |
| | `text_align` | `TextAlign`（Left/Center/Right/Justify/Start/End） |
| | `text_transform` | `TextTransform`（None/Uppercase/Lowercase/Capitalize） |
| | `white_space` | `WhiteSpace`（Normal/NoWrap/Pre/PreWrap/PreLine） |
| | `text_decoration` | `Array[TextDecoration]`（Underline/LineThrough/Overline；`none` → []） |
| | `text_overflow` | `TextOverflow`（Clip/Ellipsis） |
| | `line_clamp` | Int（`-webkit-line-clamp`/`line-clamp`；0 = 无） |
| | `text_shadow` | `Array[@css.Shadow]` |
| 视觉 | `background_color` | `Color`（缺省 transparent） |
| | `background_image` | `@css.BackgroundImage`：`NoImage` / `LinearGradient(angle_deg, Array[GradientStop { color, position : Double? }])`（angle: CSS 约定 0=向上、180=向下；position: 0..1 或 None）/ `RadialGradient(shape, stops)` / `Url(String)` |
| | `box_shadow` | `Array[@css.Shadow { offset_x, offset_y, blur, spread, color, inset }]` |
| | `filter` | `Array[@css.FilterFunc]`（`Brightness/Contrast/Saturate/Grayscale/Invert/Sepia/Blur/HueRotate/DropShadow/Opacity/Unknown`，`to_string()`） |
| 3D/变换 | `transform` | `Array[@css.TransformFunc]`（见下） |
| | `transform_origin` | `TransformOrigin { x : Length, y : Length }`（缺省 50%/50%；关键字 left/top→0% center→50% right/bottom→100%；仅 x/y，z 忽略） |
| | `perspective` | Double px（`none` → 0；em/rem 已解析） |
| | `transform_style` | `@css.TransformStyle`（Flat / Preserve3d） |
| | `backface_visibility` | `@css.BackfaceVisibility`（Visible/Hidden） |
| | `translate_x/translate_y/translate_z` | Double px（独立变换属性 `translate`/`translate-x`/`translate-y`/`translate-z`；缺省 0；`%` 不支持→保持 0） |
| | `scale` / `scale_x` / `scale_y` | Double（缺省 1/1/1；最终 x 缩放 = `scale * scale_x`，y = `scale * scale_y`；`scale(2,1)` 只写 x/y 分量） |
| | `rotate` / `rotate_x` / `rotate_y` | Double deg（`rotate`/`rotate-z`、`rotate-x`、`rotate-y`；缺省 0） |
| | `skew_x` / `skew_y` | Double deg（缺省 0） |
| 杂项 | `cursor` | String（缺省 `"auto"`；继承） |
| | `pointer_events` | String（缺省 `"auto"`） |
| | `object_fit` | `ObjectFit`（Fill/Contain/Cover/None/ScaleDown） |
| | `list_style` | `ListStyle`（Auto/None/Disc/Circle/Square/Decimal） |
| | `aspect_ratio` | Double（0 = 未设；`16 / 9` → 1.777…） |
| 动画 | `animations` | `Array[@css.AnimationSpec { name, duration(ms), delay(ms), timing, iteration_count(-1=∞), direction, fill_mode, play_state }]`（简写解析；`animation-*` 长写覆盖第 1 项） |
| | `transitions` | `Array[@css.TransitionSpec { property, duration(ms), delay(ms), timing }]`（`transition-*` 长写覆盖第 1 项） |
| 扩展 | `custom` | `Array[(String,String)]`（解析后的 `--x` 字符串，继承；`get_custom`） |
| | `extra` | `Array[(String,String)]`（未类型化属性原文；`get_extra`） |

### 3D / transform 读取说明（供 render/scene 转矩阵）
- `transform` 是**函数列表**（按声明顺序）：`Translate(Length,Length)`、`TranslateX/Y/Z(Length)`、`Translate3d(Length,Length,Length)`、`Scale(Double,Double)`、`ScaleX/Y/Z(Double)`、`Scale3d(Double,Double,Double)`、`Rotate(Double)`、`RotateX/Y/Z(Double)`、`Rotate3d(Double,Double,Double,Double)`（x,y,z + 角度 deg，轴未归一化）、`Skew(Double,Double)`、`SkewX/Y(Double)`、`Perspective(Length)`、`Matrix(Array[Double])`（6: a,b,c,d,e,f）、`Matrix3d(Array[Double])`（16，列主序按 CSS 语义原样）、`Unknown(String)`（未识别函数名/参数无效，建议忽略）。
- 角度已统一为 **deg**；`translate*` 的百分比保留在 `Length` 里（`unit == Percent`），由转矩阵方按盒宽/高解析；`translateZ` 百分比无意义（CSS 规范也不允许，保留原值由调用方忽略）。`perspective()` 函数里的 Length 同理（通常 px）。
- `transform_origin` 的 `%` 相对盒宽/高；转为盒内偏移 = `x% * width` / `y% * height`。
- `perspective` 属性（Double px）在父容器上（如 `.tilt-stage { perspective: 1000px }`）；`transform: perspective(800px) ...` 在元素自身 transform 列表内。
- **独立变换属性与 transform 列表叠加**：hn/CSS 独立属性 `translate-x/translate-y/translate-z`、`scale/scale-x/scale-y`、`rotate/rotate-x/rotate-y`、`skew-x/skew-y` 单独存字段（供 `@keyframes` 采样/动画插值，C99 语义）。转矩阵建议顺序（与 CSS 常规一致）：`translate(translate_x, translate_y, translate_z)` → `rotate(rotate, rotate_x, rotate_y)` → `scale(scale*scale_x, scale*scale_y, 1)` → 再依次乘 `transform` 列表（若同时声明；hn 示例通常只用其中一种）。`rotate` 为绕 Z，`rotate_x/y` 为绕 X/Y；`scale` 与 `scale_x/scale_y` 相乘。
- `transform-style: preserve-3d` 决定子级是否继承父 3D 矩阵；`backface-visibility: hidden` 供背面剔除。
- `box-shadow`/`filter`/`background_image` 已结构化，供 paint 直接消费；`filter` 的 `Brightness/Contrast/Saturate` 与 C99 对应（其余为扩展，渲染未实现时可忽略）。

## 7. 支持矩阵（HTML / CSS / Style）

| 能力 | 状态 | 备注 |
|---|---|---|
| HTML 元素/属性/void/自闭合/注释/doctype/隐式 html/head/body | ✅ | 常见子集 + 容错；`<template>` 当普通元素 |
| 实体（常用命名 ~170 + 数字/hex + 少量无分号 legacy） | ✅（子集） | 非完整 WHATWG 2,231 表；未知实体原样 |
| raw text（style/script/xmp/iframe/noembed/noframes/plaintext）+ RCDATA（title/textarea） | ✅ | script 不执行 + 诊断 |
| 错嵌套/未闭合/隐式闭合/重复属性/stray end | ✅ | 简化 adoption agency（格式化元素重建）；不实现 Foster parenting/表格规范全量 |
| `<include src>` 嵌套/相对目录/环/深度/配额/注释占位/诊断 | ✅ | 源码级预处理；无 `src` 丢弃；注释内不展开 |
| hn 扩展（`hn-*`/`hx-*`/自定义标签/`<meta name="hn-*">` manifest/link 保留） | ✅ | 全部字段保留；窗口尺寸/标题/透明/frameless/theme 等结构化 |
| `<style>` 内容 / `style` 属性 / `<style media>` / 外链占位 | ✅ | 外链需宿主读文件；文档交错顺序未保留 |
| CSS tokenizer / 规则 / 声明 / 注释 / 字符串 / url() | ✅ | 子集；bad-url/unicode-range 等细节未做 |
| 选择器（tag/.class/#id/*/属性/复合/后代/子/兄弟/群组/伪类集） | ✅ | 伪元素/未知伪类/`:has`/`:nth-of-type` → 规则跳过 |
| specificity / `!important` / 来源顺序 / inline / UA | ✅ | UA 表对齐 C99 |
| 简写（margin/padding/border*/flex/gap/background/list-style）与长写级联顺序 | ✅ | `font`/`inset`/`place-*`/`flex-flow` 未展开（进 extra） |
| 自定义属性 `--x` / `var()` / fallback / 继承 / 环检测 | ✅ | 前向引用支持；unresolved 声明丢弃 |
| 媒体查询（width/height/aspect-ratio/orientation/color-scheme/hover/pointer） | ✅ | 无范围语法/`only` 忽略/`print` 恒假 |
| `@keyframes` 解析 + animation/transition 简写/长写 | ✅ | 仅解析保留；**未做按时间采样/插值**（lead 动画层消费 `AnimationSpec`+`Keyframes`；需要 helper 可加） |
| 继承/初始值/`inherit`/`initial`/`unset` | ✅（近似） | 非继承属性 `inherit` ≈ unset；自定义属性 CSS-wide 未处理 |
| 值：长度/颜色/rgb/hsl/命名色/transform 2D+3D/shadow/filter/渐变/background/animation/transition | ✅ | `calc()`、`clamp()/min()/max()`、`var()` 在自定义值外嵌套函数（如 `calc(var())`）、多背景层、`conic-gradient` 未做 |
| 文本/flex/盒/定位/背景/3D 字段（§6 表） | ✅ | Grid 值只解析 `display`；`clip-path`/`mask`/`content` 等进 extra；border 只支持实线（dashed/dotted 存宽度按实线画） |
| 伪类状态（hover/active/focus/focus-visible/focus-within/checked/disabled/enabled/root/empty/link/visited + states 覆盖） | ✅ | 每次状态变更全量重算（无增量）；`visited` 需显式 state |
| 组件/集成辅助：`ComputedStyles.get(id)`、`keyframes`、`diagnostics`、`StyleEnv` | ✅ | 见 §2/§6 |

### 已知缺口 / 后续（按优先级）
1. **性能**：级联为 debug native 实测偏慢（见 §8）；优化路线：规则级预展开（无 `var()` 声明编译期展开成 Assign 列表）、长写候选直插 `expanded` 跳过 `winners` Map、按 property-id 整数 switch 替代 String match、样式表内联 `style` 解析缓存、`ComputedStyle` 紧凑化/复用；wasm release 实测需在 lead 的 wasm 基准里测（本机 native release 链接失败）。
2. **@keyframes 时间采样 / 动画应用**：当前只提供解析结果与 `styles.get_keyframes`；未在 t 处覆盖 `rotate/opacity/...` 到 ComputedStyle。lead 若需要可加 `apply_keyframes(st, kf, t, easing)` helper（半天内可补）。
3. **完整 WHATWG 命名实体表**（2,231）与 HTML5 全量树构建（adoption agency 完整算法、表格 foster parenting、foreign content SVG/MathML、`<template>` 惰性 fragment、CDATA、脚本转义状态）：当前为超集骨架 + 常见容错，**不宣称 html5lib 全量 conformance**（未跑 8,221 用例）。
4. **CSS**：`calc()/min()/max()/clamp()`、多背景层、`conic-gradient`、嵌套 CSS、`::before/::after`、`:has`、`@supports`、`@font-face`、`@import`（跳过不加载）、`font`/`inset` 简写、`overflow-x/y`、`border-*-radius` 四角、非继承属性 `inherit`、无效值回退次高候选、`<link>`/`<style>` 严格文档交错序。
5. **文本/布局无关项**：`text-transform` 未改写文本（C99 在样式层改写；留给文本栈/渲染）；`letter-spacing/word-spacing` 已提供 px；`float/clear` 未解析（进 extra）。
6. **诊断偏移**：include 展开后与 token 级错误 offset 为当前源/文本下标，不是严格原文绝对位置。

## 8. 性能基准（2000 卡）

**运行**：`cd engine && moon test ./style --target native -f 'bench*'`（debug native；`@env.now()` 毫秒；每项取 10–20 轮平均；本机 Apple Silicon）。
**注意**：`moon bench`/`--release` native 在本机链接失败（缺 `_mi_malloc` 等，`dom` 空包同样失败）→ 以下为 **debug** 数据；wasm release 构建通过但未在该环境跑分。C99 基线（196KB 2000 卡，`-O2`）：parse ~4ms / layout ~11.7ms / paint ~15.5ms。

| 场景 | 规模 | HTML parse | CSS parse | cascade | full（parse+css+cascade） |
|---|---|---|---|---|---|
| 轻量 2000 卡（单 div/卡，贴近 C99 规模） | 122KB，2,007 元素，2000 张 `.card`（内联 style）+14 条作者规则 | 3.1ms | <0.2ms | 31.5ms | **34.0ms** |
| 重 2000 卡（4 元素/卡：title/meta/pill + `.card`） | 308KB，8,008 元素，2,000 张卡 | 10.1ms | 0.1ms | 74.9ms | **85.7ms** |

拆分（重场景，8004 元素）：`inline parse 2000 次 = 2.4ms`；`cascade 无作者规则（仅 UA+inline）= 27.6ms`；`cascade 含作者规则 = 74.9ms`。
（已做一轮优化后：规则声明编译期预展开直入长写候选，省掉每元素 winners→expanded 两遍；共享不可变空数组 + custom/extra copy-on-write；轻量场景 48.8→34.0ms、重场景 109.3→85.7ms。）
**解读与 profile 线索**：
- HTML parse 2.9–9.7ms 已接近/略慢于 C99（debug）；CSS parse 可忽略。
- **热点在级联**：作者规则带来的候选匹配 + 每元素 `Map`（winners/expanded/var cache）+ 每属性 `strip_ws`/值解析 + `ComputedStyle` 大结构 + 每元素 13 个小数组分配（debug 模式 GC/无内联放大）。粗算每元素 12–23µs（debug）；release/wasm 预计明显更低但未实测。
- 已做优化：**规则声明编译期预展开**（无 var()/非自定义/非 CSS-wide 声明在建索引时展开成长写 `PreDecl`，匹配时直接进 expanded；`--x`/含 var() 的声明才走运行时 winners）；共享不可变空数组 + custom/extra copy-on-write；规则按最右 `#id/.class/tag/universal` 建桶；`:nth-child/:first/:last` 用 `elem_index/elem_count` O(1)；`match_compound` 仅状态伪类才求值 `PseudoState`；class 桶查找用 `StringView`（零分配）；`@`-media 编译期过滤；`border-width/color/radius` 复用 `LengthContext`；非 `var()` 非简写值跳过展开。
- 下一步高杠杆：`Map[String, Winner]` 换小数组/固定属性 ID 分发；inline style 解析缓存；winners/var 环境延迟分配（无 dynamic/inline 元素跳过）；`ComputedStyle` 紧凑化；按阶段 profile（本机无 release 数据）。
- 诚实口径：当前实现功能优先，**尚未达到 C99 的 style 性能**；先在 lead 的 wasm/wasmtime 管线里量真实 release 数字再决定优化顺序（若 wasm release 下 full 2000 卡在 20–40ms 级，对 Phase 0 垂直切片可接受，Phase 1 再收口）。

## 9. 测试清单（33 tests，native）

- `dom/dom_wbtest.mbt`：append/属性/查询/序列化/class token。
- `html/html_wbtest.mbt`：基础、隐式结构、doctype/注释、属性（引号/无引号/布尔/重复/实体/小写）、void+自闭合（自定义 `/>` vs 标准忽略）、raw/RCDATA、实体（命名/数字/hex/未知/legacy/非法）、畸形与恢复（adoption 简化、未闭合、错嵌套、p 隐式、li 隐式、嵌套 a）、hn 扩展（hn-*/hx-*、hn-scene/mesh/light/camera、manifest 全字段+默认值、link/style 提取、inline）、include（嵌套相对路径、缺失/环/深度/配额/注释/无 src/独立 `expand_includes`/无 include 快路径）、tokenizer 面。
- `css/css_wbtest.mbt`：tokenizer、选择器解析/specificity/失效规则（伪元素/未知/空）、样式表+@media+@keyframes+未知 at-rule、inline 解析、值解析（长度/颜色/transform/shadow/渐变/animation/transition/filter）。
- `style/style_wbtest.mbt`：基础、级联（specificity/顺序/important/inline/UA）、继承/initial/inherit/unset/opacity、简写与长写顺序（margin/border/flex/gap/background）、变量与 fallback/前向引用/自定义属性继承、媒体查询+style media 属性+prefers-color-scheme、伪类状态（hover 祖先/active/focus/focus-within/checked/disabled/nth/first/last/not/states 覆盖）、3D/视觉字段（transform 列表/渐变/阴影/filter/独立变换/透视/origin）、keyframes+animation+transition、文本/flex/杂项/extra/无效值、page API（external vs embedded 顺序）、examples 风格页面（include-demo 式 + hn-scene + hover）。
- `style/style_wbtest.mbt` 另含 `showcase-style cascade` 回归（page 渐变/三段 stops、tilt-card transform 列表/preserve-3d、tilt-stage perspective=1000+flex、panel 尺寸、card-gloss 渐变/translateZ、hn-mesh block）。
- `style/bench_test.mbt`：2000 卡基准 + 组件 profile（打印 `[bench ...]` 行；断言仅做非零 sanity）。
- 参考/来源说明：用例为自写；语义对照 C99 `hn_style.c` UA 表与 `hn_html.c` include 语义、WHATWG/CSS 规范；未复制 `moonbit-community/html` 或 `mizchi/css` 源码（仅阅读其 API/测试口径）；命名实体表来自 WHATWG 公开数据常用子集。

## 10. 集成注意（给 lead）

- `ComputedStyle`/`TransformOrigin`/`@css.Color`/`Length`/`GradientStop` 已由 lead 改为 `pub(all)`（保持字段名与语义不变；本文件 §6 字段表即契约）。若再改类型请同步本文件。
- 任何一次 `compute_*` 都是**全量重算**（无缓存/增量）；热更新/状态/窗口 resize 后重新调用即可（`StyleEnv.with_viewport` 变化会影响 `@media`、`vw/vh`、rem 基准只受 `root_font_size` 影响）。
- `style` 输出只含作者+UA 计算值；`display:none` 元素仍有 `ComputedStyle`（由 layout 决定跳过子树）；文本节点 `styles.get(id)` 为 `None`。
- `opacity` 继承（C99 口径）：渲染时若按节点应用 opacity，不要与父级再次相乘；若要做标准分组透明度，需改为不继承（告知我改）。
- 伪 3D 建议：`transform` 列表逐项乘矩阵；`perspective` 属性在父容器（`.tilt-stage`）→ 投影矩阵；`transform_style=Preserve3d` 时子级共用父投影；独立 `translate/rotate/scale` 字段用于 `@keyframes` 采样/动画插值（与 `transform` 列表二选一或按 §6 顺序叠加）。
- `<include>`：用 `parse_with_loader`（不是 `parse`）；loader 收到归一化路径（含 `base_dir` 前缀）；返回 `None` 走 missing 占位。`base_dir` 传页面目录（`""` = 应用根）。
- 外链 CSS：`stylesheet_links` 取 href → 宿主读文本（HTML 片段或 .css 均可）→ 按文档顺序传 `compute_page_styles(doc, [text...], env)`；内嵌 `<style>` 在其后；inline 最后。
- `@keyframes`：用 `styles.keyframes` / `styles.get_keyframes(name)`；`KeyframeStop.declarations` 的 value 是 token 数组，可用 `tokens_to_string` 查看；需要按 t 采样可让我补 helper。
- 诊断：`ParseResult.diagnostics`（HTML/include）、`Stylesheet.diagnostics`（CSS 解析）、`ComputedStyles.diagnostics`（聚合）；解析/级联不抛异常。
- `engine/README.md` 的包布局与 `hn:os` 约定不变；本任务未改 `cmd/`、`render/`、`scene/`、`layout/`、`host/`、`demos/`、`docs/` 或 C99 源码。
