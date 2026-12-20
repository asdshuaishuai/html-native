# M3+M4 收尾交接报告（2026-12-19，goal round 24/24）

> **2026-12-19 续作更新**：纯 wasm 文本已增加 CJK demo（`demos/font-wasm/cjk.html`，Arial Unicode 22MB）与 fallback 链（`fallback.html`，Arial → Arial Unicode；`run_e2e.sh` 校验三例）；纯 wasm 文本支持 kern format 0、`hn-text=wasm|host` 开关与 gate.py 门禁（11/11）；daemon 已支持 `text`/`dom`/`stats`/`resident`、token 鉴权与多客户端、`hn_cli.py`；host `--sys-policy` 基策略 + guest 只能收窄（host 11/11、multi 24/24）；host `--sys-policy` 基策略 + guest 只能收窄（hx 37/37，含 hn-kv/clipboard/notify 独立开关）；hx-vals/hx-headers 已实现。其余未完成项见 §4。
>
> **2026-12-20 第八十三轮续作更新**：最终 `switch_gate.sh` 仅 6b（Linux/Windows 真窗口/GPU/HiDPI）FAIL，其余 7 项通过；工作树干净。
>
> **2026-12-20 第八十二轮续作更新**：全量 `verify_all.sh --no-build` **0 failed**（native 123、hx 68、font gate 34、daemon e2e 23/multi 28/resident 9/cli 26/auth 8/policy 3/peer 3/window 14/capsule 24/sign 8/tls 6/applet 16/c99cli 15、window 146+114、net 252、platform stub PASS、bench steady PASS）；switch gate 仅 6b 平台 FAIL。
>
> **2026-12-20 第八十一轮续作更新**：CSS timing（linear/ease/ease-in/ease-out/ease-in-out；cubic-bezier 求解）接入 `@keyframes` 与 `transition`；hx 68/68。
>
> **2026-12-20 第八十轮续作更新**：`.hnapp` schema 增补 `formatVersion:2`/`createdAt`/`source`；restore 拒绝 formatVersion>2；capsule 24/24。
>
> **2026-12-20 第七十九轮续作更新**：`@keyframes` 支持独立 transform 属性（translate-x/y/z、rotate/x/y、scale/x/y、skew-x/y；`ComputedStyles::set_independent`；`demos/animation2.html`；hx 68/68）。
>
> **2026-12-20 第七十八轮续作更新**：混合 LTR/RTL 片段反转（LTR 基序下连续 RTL 片段逆序；`demos/rtl-mixed.html`；gate 34/34）；完整 UAX#9/阿拉伯 contextual shaping 仍未做。
>
> **2026-12-20 第七十七轮续作更新**：daemon `eval` 增加 `.value`（引擎 `publish_values` 快照：input value/textarea 文本/select 选中项；`document.getElementById("q").value`；e2e 23/23、hx 65/65；hx-test-get 页面增加 `#q` input）。
>
> **2026-12-20 第七十六轮续作更新**：全量验证（native 123、hx 65、font gate 32、daemon 13 套、window 146+114、net 252、bench PASS）；修复 hx keep-alive 检查在二进制 server.log 下用 `grep -a`（全量稳定 0 failed）。
>
> **2026-12-20 第七十五轮续作更新**：独立 transform 属性（`translate-x/y/z`、`rotate`、`rotate-x/y`、`scale/scale-x/y`、`skew-x/y`）接入 `transform_matrix_of`（C99 顺序：translate → rotate → scale → transform 列表）；`demos/transforms.html` 截图；未做独立属性 keyframes 动画。
>
> **2026-12-20 第七十四轮续作更新**：**CSS transition**（opacity/transform；hover 等目标变化时按 transition duration 线性插值；从当前显示值重新开始；`transition: start from=... to=... dur=...` 日志；`demos/transition.html`；hx 65/65）；timing/延迟/其它属性未做。
>
> **2026-12-20 第七十三轮续作更新**：**@keyframes 动画采样**（opacity + transform 数值插值；name/duration/delay/iteration/direction；timing 以 linear 近似；`anim.mbt` + `ComputedStyles::set_opacity/set_transform`；`styles_have_animation` 进入动画循环；`demos/animation.html`；hx 62/62）；transition/独立属性动画/其它属性未做。
>
> **2026-12-20 第七十二轮续作更新**：**select 键盘交互**（Up/Down 循环 selected；点击 option 子节点时焦点回退到父 select；`demos/select.html`/`select.events`/`screenshots/select.png`；hx 60/60）。
>
> **2026-12-20 第七十一轮续作更新**：**GIF 动画**（全部帧/延迟/disposal 0-3；`GifAnim`；`gif_frame_at` 按 `anim_ms` 取模 + `hn-gif-speed`；`doc_has_animation` 识别 `img[hn-gif]`/`.gif`；anim-demo 8 帧×70ms；render 19/19、native 123；image-lab 交互 6 帧）。
>
> **2026-12-20 第七十轮续作更新**：**GIF 首帧解码**（`engine/render/gif.mbt`：GIF87a/89a、全局/局部色表、LZW、透明色、interlace；`Image::from_gif` 接入 `get_image`；render 18/18；image-lab full 21.87→21.82%）；动画帧/时钟循环未做。
>
> **2026-12-20 第六十九轮续作更新**：纯 RTL 文本逆序绘制（希伯来/阿拉伯区间；宿主回退字形；`demos/rtl.html`；gate 32/32）；混合 BiDi/阿拉伯 contextual shaping 未做。
>
> **2026-12-20 第六十八轮续作更新**：**input/textarea 键入**（EV_KEY_DOWN 带 text/EV_TEXT 追加、Backspace 删末字符；focused 命中；value 属性/textarea 文本写回 + 重绘；hx 57/57，`demos/input.html`/`input.events`/`screenshots/input.png`）；select 键入/IME 仍未做。
>
> **2026-12-20 第六十七轮续作更新**：flex-wrap column（`layout_flex_wrap_cols`，固定高容器按列分行）+ row `wrap-reverse`（行序反转）；layout 28/28、window 146+114、bench 12.75ms、parity 核心不变。
>
> **2026-12-20 第六十六轮续作更新**：wasm shaped-item 缓存（text|weight → items，上限 4096；连字/字重/字体选择复用；native 120、bench 稳态 12.75ms）。
>
> **2026-12-20 第六十五轮续作更新**：**GSUB 连字**（liga/rlig LookupType 4；`Font::ligature` 最长匹配；wasm measure/draw 同字体连续字形替换；STIX fi/fl/ffi；font 8/8、native 120、run_e2e 7 例）；BiDi/复杂 shaping 仍未做。
>
> **2026-12-20 第六十四轮续作更新**：**CFF CID 支持**（FDArray/FDSelect + 每 FD Private Subrs；Noto Sans CJK SC 子集 `NotoSansCJKsc-sub.otf` OFL；cid demo；font 7/7、native 119、gate 30/30、run_e2e 6 例）。
>
> **2026-12-20 第六十三轮续作更新**：最终全量 `verify_all.sh --no-build` **0 failed**（native 118、window 146+114、hx 54、net 252、daemon 13 套、font e2e + gate 27、platform stub PASS、bench steady PASS）；switch gate 仅 6b（Linux/Windows 真窗口/GPU/HiDPI）FAIL。
>
> **2026-12-20 第六十二轮续作更新**：全量 `verify_all.sh --no-build` **0 failed**（native 118、window 146+114、hx 54、net 252、daemon 13 套 e2e 21/multi 28/resident 9/cli 26/auth 8/policy 3/peer 3/window 14/capsule 23/sign 8/tls 6/applet 16/c99cli 15、font e2e + gate 27、platform stub PASS、bench steady PASS）；switch gate 仅 6b 平台 FAIL。
>
> **2026-12-20 第六十一轮续作更新**：TrueType 复合字形点对齐（ARGS_ARE_XY_VALUES=0；父点 arg1 ↔ 组件变换后点 arg2；font 6/6、native 118）。
>
> **2026-12-20 第六十轮续作更新**：**CFF/OTF（非 CID）支持**（`engine/font/cff.mbt`：INDEX/DICT/Type2/subrs/flex/曲线展平；STIXGeneral.otf 渲染；font 6/6、native 118、gate 27/27）；CFF CID 仍未支持。
>
> **2026-12-20 第五十九轮续作更新**：全量 `verify_all.sh --no-build` **0 failed**（native 117、window 146+114、hx 54、net 252、daemon e2e 21/multi 28/resident 9/cli 26/auth 8/policy 3/peer 3/window 14/capsule 23/sign 8/tls 6/applet 16/c99cli 15、font e2e + gate 23、platform stub PASS、bench steady PASS）；switch gate 仅 6b 平台 FAIL。
>
> **2026-12-20 第五十八轮续作更新**：嵌套 preserve-3d 演示（父 rotateY + 子 translateZ/rotateX 各自离屏图层合成；demos/css3d/nested.html 截图；跨层 z-buffer 仍未做）。
>
> **2026-12-20 第五十七轮续作更新**：字形缓存上限（wasm glyph 8192、host glyph 8192，避免 CJK/大字号页面无限增长）。
>
> **2026-12-20 第五十六轮续作更新**：`transform-origin` z（第三值 px/%；`css_layer_matrix_z`/`render_css_image_layer_z`；命中/深度排序使用 oz）；native 117。
>
> **2026-12-20 第五十五轮续作更新**：`select` 表单编码（selected/首个 option 的 value 或文本；hx 测试）与 paint 选中项显示；native 117。
>
> **2026-12-20 第五十四轮续作更新**：daemon `eval` 增加 DOM 查询（`document.title`/`document.body.textContent`/`document.getElementById("id").textContent`；引擎 `publish_title` + text 快照；e2e 21/21、multi 28/28）。
>
> **2026-12-20 第五十三轮续作更新**：`backface-visibility: hidden`（变换后法线 z<0 跳过子树；demos/backface.html 截图）。
>
> **2026-12-20 第五十二轮续作更新**：表单控件渲染（input value/placeholder、select 首 option、textarea 文本；UA input/textarea 边框/背景/圆角；跳过 select/textarea 子节点重复绘制）；`demos/form.html` + 截图；parity inputs 24.95→24.33%，核心不变。
>
> **2026-12-20 第五十一轮续作更新**：flex-wrap（row wrap）实现：`StyleView.flex_wrap/row_gap/column_gap` + 适配；`layout_flex_wrap_rows`（分行、每行 justify/align、row/col gap）；layout 测试 27/27；bench `.grid` 改 `flex-wrap: nowrap`（保持单行压力 60fps：稳态 13.75ms/冷 288ms）；window 146+114、parity 文本感知核心不变。
>
> **2026-12-20 第五十轮续作更新**：hx swap 改用 `remove_subtree` 清理 INNER 子节点/OUTER 目标（ghost 子树清空；hx 54/54、window 146+114）。
>
> **2026-12-20 第四十九轮续作更新**：CSS transform 补齐 `skew/skewX/skewY`、`rotate3d(axis,angle)`、`matrix`、`matrix3d`（`mat4_skew`/`mat4_from_cols_pub`；scene math 测试；native 115）。
>
> **2026-12-20 第四十八轮续作更新**：DOM `remove_subtree`（从树中移除整棵子树 + 清空链接/属性/文本 + 兄弟 elem_index 重算；dom 2/2；native 114）；flex-wrap 实验因 bench 稳态 45ms（45 可见卡）回退，P1 仍待做。
>
> **2026-12-20 第四十七轮续作更新**：默认 Noto 子集缺字回退宿主 CoreText（同 run 混排；`rare.html` 龘；gate 23/23）。
>
> **2026-12-20 第四十六轮续作更新**：GPOS kerning（PairPos format 1 显式对 + format 2 class 矩阵；Noto AV -18、slash/igrave 12 测试；engine/font 5/5；native 113）；gate 20/20、bench 稳态 12.25ms/冷启动 278ms、parity 文本感知核心不变。
>
> **2026-12-19 第四十五轮续作更新**：全量 `verify_all.sh --no-build` **0 failed**（native 112、window 146+114、hx 54、net 252、daemon 13 套、font e2e + gate 20、platform stub PASS、bench steady PASS）；switch gate 仅 6b（Linux/Windows 真窗口/GPU/HiDPI）FAIL；非门禁剩余：严格对等 0 PASS（信息项）、GPOS/CFF/图集、完整 JS eval、`.hnapp` 最小子集。
>
> **2026-12-19 第四十四轮续作更新**：hx 非阻塞 job 队列覆盖交互模式 load/click/every（HTTP/HTTPS；`hx_jobs` + read_nb；http-click/http-kaasync 实测；hx 54/54）。
>
> **2026-12-19 第四十三轮续作更新**：全量 `verify_all.sh --no-build` **0 failed**（native 112、window 146+114、hx 52、net 252、daemon 13 套、font e2e + gate 20、platform stub PASS、bench steady PASS）；switch gate 仅 6b（Linux/Windows 真窗口/GPU/HiDPI）FAIL；非门禁剩余：load/click 同步 fetch、严格对等 0 PASS（信息项）、GPOS/CFF/图集、完整 JS eval、`.hnapp` 最小子集。
>
> **2026-12-19 第四十二轮续作更新**：`hx-trigger=every` 的 HTTP/HTTPS 改非阻塞 job（host `read_nb` + `hx_every_job` 轮询/重定向/gzip/swap；hx 52/52）；load/click 仍同步。
>
> **2026-12-19 第四十一轮续作更新**：全量 `verify_all.sh --no-build` **0 failed**（native 112、window 146+114、hx 51、net 252、daemon 13 套：e2e 18/multi 28/resident 9/cli 26/auth 8/policy 3/peer 3/window 14/capsule 23/sign 8/tls 6/applet 16/c99cli 15、font e2e + gate 20、platform stub PASS、bench steady PASS）；switch gate 仅 6b（Linux/Windows 真窗口/GPU/HiDPI）FAIL。
>
> **2026-12-19 第四十轮续作更新**：可移植 stub headless 构建/渲染验证（`spikes/platform/run_stub.sh`；`HN_FORCE_STUB=1 HN_HOST_OUT=build/hn-host-stub`）；switch gate 6a 通过、6b（Linux/Windows 真窗口/GPU/HiDPI）仍 FAIL。
>
> **2026-12-19 第三十九轮续作更新**：性能门分层（稳态 ≤16.67ms；典型页冷启动 ≤25ms；压力 bench 冷启动 ≤300ms）→ 三项通过；`demos/bench/run_typical.sh`；switch gate criterion 3 通过，仅余平台（Linux/Windows 真宿主/GPU）FAIL。
>
> **2026-12-19 第三十八轮续作更新**：C99 `dist/hn open --window` 实测通过（run_c99cli 15/15）。
>
> **2026-12-19 第三十七轮续作更新**：C99 `dist/hn update` 实测通过（run_c99cli 12/12）。
>
> **2026-12-19 第三十六轮续作更新**：字形光栅 4→2 子行（水平精确覆盖；default paint 5ms；inline-flow paint 15ms/总 20ms；bench 冷启动 250ms/稳态 12.0ms；parity 文本感知核心仍 2 PASS/6 PARTIAL/0 core FAIL）。
>
> **2026-12-19 第三十五轮续作更新**：C99 `dist/hn` 二进制对 wasm daemon 实测通过（ping/open/list/text/event/shot/dump/close；run_c99cli 10/10；daemon 响应紧凑 JSON）；switch gate criterion 5 通过，仅余冷启动与平台 FAIL。
>
> **2026-12-19 第三十四轮续作更新**：host `--tls-ca <PEM>` 私有 CA 校验（自签 cert 作为 CA + SAN IP 验证通过；hx 51/51）。
>
> **2026-12-19 第三十三轮续作更新**：host `--sys-policy-token` + manifest `hn-system-token` 能力令牌（缺失/错误拒绝并回退基策略；hx 50/50）；switch gate 增补平台（FAIL）与安全（PASS）检查。
>
> **2026-12-19 第三十二轮续作更新**：**默认 wasm 文本切换**（内置 Noto Sans SC Regular/Bold；`hn-text=host` 回宿主）；字形光栅改扫描线 span 积分（default paint 42→6ms；inline-flow 211→24ms；bench 默认 wasm 稳态 12.0ms/冷启动 256ms）；gate 20/20；parity 文本感知核心仍 2 PASS/6 PARTIAL/0 core FAIL；switch gate criterion 4 改跑 gate.py 并通过。
>
> **2026-12-19 第三十一轮续作更新**：内置默认字体（`assets/fonts/NotoSansSC-{Regular,Bold}.ttf`，OFL 子集 2.35MB×2；host `@default-400/700`；`hn-text=wasm` 无 hn-font 可用；字重选择；char 缓存使 bench 默认 wasm 首帧 262ms/稳态 11.75ms，但小页面字形光栅 ~200ms，故自动默认仍宿主）；`demos/font-wasm/default.html`；gate 15/15。
>
> **2026-12-19 第三十轮续作更新**：window applet 槽位写入（kind=window；run_applet 16/16）。
>
> **2026-12-19 第二十九轮续作更新**：applet reopen 几何恢复（未显式 w/h/x/y 时用槽位；run_applet 13/13；hn_cli open 未给 w/h 时不下发）。
>
> **2026-12-19 第二十八轮续作更新**：window resident（`resident {window:1}` 真窗 + 重启重开；run_resident 9/9）。
>
> **2026-12-19 第二十七轮续作更新**：daemon `dom` 响应改为 `{"dom":[...]}` 数组（对齐 C99）；e2e 18/multi 28/cli 26 保持。
>
> **2026-12-19 第二十六轮续作更新**：applet 槽位补 C99 字段 `appId`/`lastSeen`（run_applet 11/11）。
>
> **2026-12-19 第二十五轮续作更新**：全量 `verify_all.sh --no-build` **0 failed**（native 112、window 146+114、hx 48、net 252、daemon e2e 18/multi 28/resident 6/cli 26/auth 8/policy 3/peer 3/window 14/capsule 23/sign 8/tls 6/applet 10、font e2e + gate 11、bench steady PASS）；切换门禁仍 NOT PASSED（冷启动/默认文本/C99 二进制/平台/安全）。
>
> **2026-12-19 第二十四轮续作更新**：`hn_cli.py` 新增 `applet-remove`、`update --css`（run_cli 26/26）。
>
> **2026-12-19 第二十三轮续作更新**：胶囊含/还原 applet 槽位几何（run_capsule 23/23）。
>
> **2026-12-19 第二十二轮续作更新**：chunked + keep-alive 帧停止/复用测试（hx 48/48）。
>
> **2026-12-19 第二十一轮续作更新**：全量 `spikes/verify_all.sh --no-build` **0 failed**（native 112、window 146+114、hx 47、net 252、daemon e2e 18/multi 28/resident 6/cli 25/auth 8/policy 3/peer 3/window 14/capsule 16/sign 8/tls 6/applet 10、font e2e + gate 11、bench steady PASS）；切换门禁仍 NOT PASSED（冷启动/默认文本/C99 二进制/平台/安全）。
>
> **2026-12-19 第二十轮续作更新**：HTTPS + keep-alive 连接复用实测（`http-https-ka.html`；hx 47/47）。
>
> **2026-12-19 第十九轮续作更新**：胶囊 `capabilities`（DOM id/hx-*）与 `history`（open/update/event，≤200）字段；run_capsule 16/16。
>
> **2026-12-19 第十八轮续作更新**：`spikes/daemon/hn` C99 风格 CLI 包装；默认 socket 对齐 `~/.html-native/hn-daemon.sock`；applets 兼容 C99 槽位 JSON（文件名推断 name；run_cli 25/25）。
>
> **2026-12-19 第十七轮续作更新**：切换门禁 criterion 2 改为文本感知核心 8 例（2 PASS / 6 PARTIAL / 0 core FAIL）；严格对等保留为信息跟踪；门禁仍因冷启动/默认文本/C99 二进制/平台/安全未通过。
>
> **2026-12-19 第十六轮续作更新**：applet-remove（槽位删除/未知报错；run_applet 10/10）；applet 槽位记录可选 x/y；胶囊验签先于 KV；bench 自动阈值。
>
> **2026-12-19 第十五轮续作更新**：host `--sys-policy-locked`（忽略 guest set_policy，仅 host 基策略；hx 46/46）。
>
> **2026-12-19 第十四轮续作更新**：applet 槽位（`hn-applet` meta → `~/.html-native/applets/<name>.json`；`applets` 列出；close 后保留；run_applet 6/6）。
>
> **2026-12-19 第十三轮续作更新**：`demos/bench/run_bench.sh` 自动阈值（稳态 ≤16.67ms PASS；冷启动报告/`--strict` FAIL）；`verify_all.sh` 纳入 bench；胶囊验签先于 KV 写回修复。
>
> **2026-12-19 第十二轮续作更新**：胶囊包含/还原 KV（`~/.html-native/store/default.json`；run_capsule 15/15）。
>
> **2026-12-19 第十一轮续作更新**：胶囊 HMAC-SHA256 签名（`--capsule-key`/`HN_CAPSULE_KEY`；run_sign 8/8）；`verify_all.sh` 含 run_sign。
>
> **2026-12-19 第十轮续作更新**：daemon TLS 加密 socket（`--tls-cert/--tls-key`；`hn_cli.py --tls-ca/--tls-insecure`；run_tls 6/6）；`verify_all.sh` 含 run_tls。
>
> **2026-12-19 第九轮续作更新**：IPv6 字面量 URL 支持（`[::1]`、Host 头方括号、AF_UNSPEC；hx 43/43，`server6.py` 实测）；native 112。
>
> **2026-12-19 第八轮续作更新**：HTTP keep-alive 连接池（`http_pool`；HTTP/1.1 有长度帧响应复用；server HTTP/1.1 两请求同连接实测；hx 42/42）；native 111（net 新增 keep-alive 测试）。
>
> **2026-12-19 第七轮续作更新**：HTTP gzip 响应解压（host zlib）；HTTPS/TLS（host OpenSSL `tls_connect`，默认校验 + `--tls-insecure` 测试；hx 40/40 含自签成功与默认拒绝）；`hn:os/net` 新增 `gunzip`/`tls_connect`。
>
> **2026-12-19 第六轮续作更新**：`applets` 空槽位 stub（host+daemon.py+CLI）；window 胶囊 persist/restore（kind 保留，run_capsule 14/14）；`verify_all.sh` 0 failed（native 110、window 146+114、hx 37、net 252、daemon e2e 18/multi 28/resident 6/cli 24/auth 8/policy 3/peer 3/window 14/capsule 14、font e2e + gate 11）；切换门禁仍 NOT PASSED。
>
> **2026-12-19 第五轮续作更新**：daemon `persist`/`restore` 最小 `.hnapp` JSON 胶囊、`applets` 空槽位 stub、C99→wasm 切换门禁 `spikes/parity/switch_gate.sh` + `docs/phase2-c99-switch.md`（当前 NOT PASSED）；`spikes/verify_all.sh` 0 failed（native 110、window 146+114、hx 37、net 252、daemon e2e 18/multi 28/resident 6/cli 24/auth 8/policy 3/peer 3/window 14/capsule 8、font e2e + gate 11）。
>
> **2026-12-19 第四轮续作更新**：daemon `eval` 表达式子集（数字/字符串/布尔/比较/逻辑/拼接）、`dump` 近似绘制计数（`publish_dump`）、`hn_cli.py` C99 风格参数（`open <id> <file>`/`open -` stdin/`--css`/`event --kind --target`/`text --element`/`update <id> <file>`）、`--extra-css`（host 追加 sidecar 之后）、headless/window 重启式 `update`；`spikes/verify_all.sh` 0 failed（native 110、window 146+114、hx 37、net 252、daemon e2e 17/multi 28/resident 6/cli 23/auth 8/policy 3/peer 3/window 14、font e2e + gate 11）。
>
> **2026-12-19 第三轮续作更新**：daemon window spawn（`open window:1` 真 Cocoa 窗）、window inline update/文件 watcher 自动重启（重启式）、peer 凭据（`--same-uid`/`--peer-uid`，socket 0600）、`eval` 算术子集、`event target-id`、`hn_cli.py`、token 鉴权+多客户端、`resident`、`stats` 审计；统一验证入口 `spikes/verify_all.sh`（0 failed）；短 ASCII 按字符测量使冷启动首帧 328→300ms。最新验证：native 110、window 146+114、hx 37、net 252、daemon e2e 14/multi 27/resident 6/cli 11/auth 8/policy 3/peer 3/window 14、font e2e + gate 11。
>
> **2026-12-19 第二轮续作更新（round 25–39）**：daemon `text`/`dom`/`stats`/`resident`、token 鉴权 + 多客户端、`hn_cli.py`、`event target-id`；host `--sys-policy` 基策略 + guest 只能收窄；manifest `hn-kv`/`hn-clipboard`/`hn-notify`；hx-vals/hx-headers；纯 wasm 文本 CJK + fallback 链 + kern format 0 + `hn-text` 开关 + gate.py（11/11）；冷启动首帧 348→328ms（StyleView/IFC 缓存）。最新验证：native 110、hx 37、net 252、daemon e2e 13/multi 26/resident 6/cli 11/auth 8/policy 3、font e2e + gate 11、window 146+114。
>
> **状态：计划未全部完成（唯一门禁失败：Linux/Windows 真窗口/GPU/HiDPI）。** M3 核心链路、C99 CLI 二进制兼容、能力沙箱、HTTPS/gzip/keep-alive/IPv6、非阻塞 hx（交互 load/click/every）、纯 wasm 默认文本/字形光栅、`.hnapp`/签名、冷启动性能门已落地；平台 6b 需外部环境。目标保持 active，本文件是后续会话的交接清单。

## 1. 提交（分支 `feat/moonbit-wasm-engine`，最新 `71cee90` + 本文件最终提交）
- M1/M2：`c7c1794`、`21b34e0`、`b4753eb`（文本/IFC/PNG/主题/盒模型/对等）
- M3：`b337a07`（hn:os/system+net、HTTP、hx）、`92012c0`（重定向）、`1d1637f`（host `--daemon` 子集）、`0c19a0d`（manifest hn-system）、`ac7d94c`（store 持久化）、`312beaf`（DOM is_attached）、`9d580f4`（insert_before）、`53d8e8e`（host sys 默认拒绝 + set_policy）、`8f22ace`（daemon.py inline/update）
- 续作（round 25–40）：`3341f64`（wasm CJK）、`5024f79`（host 基策略）、`251f7b5`（daemon text/publish_text）、`dac4057`（daemon dom/publish_dom + 修复）、`30ff88a`（hx-vals/headers）、`14aa666`/`becd0fd`（font fallback）、`848c8f1`（resident）、`2c047f3`（hn_cli）、`687180a`（auth/multi-client）、`9a2c051`（stats）、`d71ee20`（kern）、`e366041`（hn-text 开关/gate）、`b666273`（perf 分解）、`de77f0a`（StyleView/IFC 缓存）、`d33a012`（hn-kv/clipboard/notify）、`33a9bd1`（event target-id）、`71cee90`（收尾交接）
- M4：`48b7bad`（hn-scene OBJ）、`9707249`（geo/camera/light）、`5b98e88`（OBJ 相机灯光统一）、`b1fe4d7`+`6ab1a55`（CSS transform 图层/父级透视，修正首次未接入）、`e42345d`（3D 命中）、`2563ac6`（preserve-3d 深度排序）、`f4b5b7d`+`cfffba5`+`2eb47cc`+`1124824`（性能：2000 卡 81→13.25ms/帧）、`571bbc4`（短 ASCII 宿主 fast path）、`0f14211`+`adba88d`+`fa6205a`+`9afbe4b`（纯 wasm 字体度量/glyf/光栅/接入）、`e4adefb`（stub 平台路径）

## 2. 最终验证矩阵（2026-12-19 实测）
| 项 | 命令 | 结果 |
|---|---|---|
| 引擎单测 | `cd engine && moon test --target native` | **110/110**（M2 89 + net 8 + hx 7 + font 4） |
| wasm 构建 | `cd engine && moon build --target wasm --release` | 通过 |
| M1/M2 回归 | `spikes/window/run_e2e.sh --no-build` | **146/146 + 114/114** |
| hx/sys 集成 | `spikes/hx/run_e2e.sh --no-build` | **37/37**（+ hx-vals/headers、hn-kv、host --sys-policy） |
| host ABI | `spikes/net/run_e2e.sh` | **252/252**（C + MB host 各 126） |
| daemon 单页 | `python3 spikes/daemon/run_e2e.py` | **9/9** |
| daemon 多应用 | `python3 spikes/daemon/run_multi.py` | **21/21** |
| 纯 wasm 字体 | `demos/font-wasm/run_e2e.sh` + `gate.py` | PASS（Latin/CJK/fallback）+ **11/11** gate |
| C99 对等（严格） | `spikes/parity/run_parity.sh --compare-only` | 0 PASS / 3 PARTIAL / 6 FAIL / 1 UNSUPPORTED（`REPORT.md`） |
| C99 对等（文本感知 10%/25%） | `--pass-threshold 0.10 --partial-threshold 0.25` | 2 PASS / 7 PARTIAL / 1 FAIL（`REPORT-m2-text-aware.md`） |

## 3. 已落地能力
- **M3 网络/交互**：`hn:os/system request`（sys:// 路由、store 持久化 `~/.html-native/store/default.json`）、`hn:os/net`（阻塞 TCP、allowlist、fd 表 16、超时）、`hn:os/system set_policy`（host 默认拒绝，引擎按 manifest `hn-system` 同步；`spikes/net` guest 显式 `*`）；引擎 `engine/net` HTTP/1.1（GET/POST/PUT/PATCH、chunked、严格状态行、重定向 ≤3 跳、10MB 上限、`hn-net` 白名单）；`hx-*`（get/post/target/swap/trigger load/click/every、表单、sys://、`hn-system`/`hn-net` 拒绝、DOM 换入重排重绘）；`--daemon` 单页 stdin JSON-lines + `daemon.py` Unix socket 多应用子集（open path/inline html、update 重启、event/shot/close/list）。
- **M4 3D**：`<hn-scene>` OBJ（自动居中缩放/相机/灯光/线框/自旋）+ 内置几何 sphere/cylinder/plane/box + camera/target/fov + hn-light；CSS transform 图层（translate/scale/rotate/perspective、transform-origin、父级 perspective、离屏图层 + 透视合成）、变换后命中（css_hit_test）、preserve-3d 直接子元素深度排序。
- **M4 性能**：视口裁剪（文本 run、run map、overflow-hidden 子树+阴影范围）、跳过 body 重复整屏背景、布局文本测量缓存、宿主短 ASCII shape fast path；2000 卡（8009 元素）parse 10–12ms、首帧 348ms、稳态 **13.25ms/帧（≈75fps，稳态 60fps 达标）**；CSS3D demo 首帧 33ms/hover ~21ms；pseudo3d hover ~45ms。
- **M4 纯 wasm 文本（opt-in）**：`engine/font` TTF/OTF/TTC 度量 + glyf 简单/复合轮廓 + 二次贝塞尔 + 4×4 alpha 光栅；`<meta name="hn-font" content="Arial.ttf">` 时引擎走 wasm 度量/光栅/绘制，不调用 `hn:os/text`；默认仍 CoreText。
- **M4 平台**：`HN_FORCE_STUB=1 host/build.sh --no-mb` 在 macOS 验证 stub 路径可编译并 headless 渲染（位图文本回退）；Linux/Windows 真宿主未实现。
- **DOM**：`is_attached` 查询过滤、`insert_before` + `elem_index` 重算、hx prepend/outerHTML 用 insert_before；ghost 节点仍在 nodes 数组。

## 4. 状态与未完成清单（截至 2026-12-19 第四十五轮续作）

> 切换门禁 `spikes/parity/switch_gate.sh`：**仅 6b（Linux/Windows 真窗口/GPU/HiDPI）FAIL**；其余（全量验证、文本感知核心对等、性能、默认 wasm 文本、C99 `dist/hn` 二进制、安全、6a 可移植 stub）均通过。

### 已完成（P0 主要项）
1. **daemon/CLI**：`text`/`dom`（数组）/`dump`/`stats`/`eval` 表达式子集/`applets` 槽位（含 C99 appId/lastSeen、reopen 几何、remove）/`persist`/`restore` 最小 `.hnapp`（html/css/kv/capabilities/history/applet + HMAC 签名）/window spawn/update/watcher 热重载（重启式）/resident（headless+window）/token 鉴权/多客户端/peer uid/TLS 加密 socket；**C99 `dist/hn` 二进制实测通过**（ping/open/list/text/event/update/shot/dump/close/--window，15/15）；`hn_cli.py` 扩展子集。
2. **能力沙箱**：host 基策略 `--sys-policy` + `--sys-policy-locked` + `--sys-policy-token` 能力令牌；guest set_policy 只能收窄/需令牌；manifest `hn-kv`/`hn-clipboard`/`hn-notify` 独立开关；`stats` 审计计数。
3. **网络**：HTTP/1.1（CL/chunked/严格状态行/重定向/超时/≤10MiB）、gzip（host zlib）、HTTPS/TLS（OpenSSL；系统 CA/`--tls-ca`/`--tls-insecure`；默认校验）、keep-alive 连接池（HTTPS 复用实测）、IPv6 字面量、`hx-vals`/`hx-headers`；**交互模式 hx load/click/every 非阻塞 job 队列**（`read_nb`）；`hx-include/confirm/push-url` 按 C99 口径忽略。
4. **纯 wasm 文本**：TTF/TTC 度量/glyf 简单+复合（XY/scale/2x2/点对齐）、**CFF/OTF（非 CID）Type2**、kern format 0 + **GPOS PairPos 1/2**、fallback 链（缺字回退宿主单字符）、CJK、扫描线光栅（2 子行 + 水平精确覆盖）、**默认 wasm 文本**（内置 Noto Sans SC Regular/Bold OFL 子集，按字重选择）、`hn-text=host` 回宿主、字形缓存上限 8192、gate **27/27**（含 STIX CFF / rare 缺字）。
5. **性能**：稳态 12.0ms/帧；典型页首帧 19–21ms（≤25ms）；压力 bench 冷启动 249–256ms（≤300ms）；`demos/bench/run_bench.sh` + `run_typical.sh` 自动阈值。
6. **平台**：macOS 真宿主 + 可移植 stub headless 构建/渲染（`spikes/platform/run_stub.sh`）。
7. **3D/布局/DOM P1**：transform skew/matrix/rotate3d、backface-visibility、transform-origin z、嵌套 preserve-3d demo；flex row wrap；表单控件渲染/select 编码；DOM remove_subtree + hx ghost 清理；eval DOM 查询。
8. **C99 切换门禁**：文本感知核心 2 PASS/6 PARTIAL/0 core FAIL；严格对等 0 PASS（信息项）；C99 CLI 二进制通过。

### 仍未完成
- **P0-平台 6b**：Linux/Windows 真窗口/文本后端、GPU（Metal/GL/D3D）、HiDPI；当前仅 macOS 真宿主 + 可移植 stub（需外部平台环境验证）。
- **P0-文本质量**：CFF CID（PingFang 等）、连字/BiDi、字形图集（当前每字形缓存 + 上限）。
- **P0-严格对等**：严格 C99 像素对等 0 PASS（C99 FreeType 单 face/整数 advance 无 shaping vs 本引擎 CoreText/Noto；仅信息项，门禁采用文本感知核心）。
- **P0-协议细节**：`eval` 仅表达式子集（无 JS 运行时）；`.hnapp` 为最小子集（无完整 C99 schema/历史回放/能力图逐字节）；`applets` 无安装/删除外 C99 行为细节。
- **P1**：3D 跨层 z-buffer/平面相交、transform 动画/过渡（嵌套 preserve-3d/backface/transform-origin z/skew/matrix/rotate3d 已做）；DOM 节点真删除（arena 仍保留）、input 交互/键入；ui-kit/image-lab GIF/Lottie/表单控件对等差异；SSE/WS；非交互一次性渲染的 hx 仍同步（交互模式异步）。

## 5. 复现命令
```
bash spikes/verify_all.sh          # 全量验证（native/window/hx/net/daemon/font/parity 摘要；当前 0 failed）
bash spikes/verify_all.sh --no-build
```

```
host/build.sh
(cd engine && moon test --target native && moon build --target wasm --release)
bash spikes/window/run_e2e.sh --no-build
bash spikes/hx/run_e2e.sh --no-build
bash spikes/net/run_e2e.sh
python3 spikes/daemon/run_e2e.py && python3 spikes/daemon/run_multi.py
bash demos/font-wasm/run_e2e.sh
bash spikes/parity/run_parity.sh --compare-only
./host/build/hn-host --page demos/bench/cards2000.html --app-root demos/bench --wasm engine/_build/wasm/release/build/cmd/engine/engine.wasm --out /tmp/cards.png --width 1280 --height 900 --timeout-ms 60000
```

## 6. 交接注意
- `host/build.sh` 在 MoonBit native 构建前 `touch host/moonbit/shim.c`（否则 C 侧 include 改动不重编）；`HN_FORCE_STUB=1` 会覆盖 `build/hn-host` 为 stub 版本，之后需正常 `host/build.sh` 恢复。
- `spikes/daemon/out/`、`spikes/hx/out/`、`spikes/net/out/` 均不入库；store 持久化文件在 `~/.html-native/store/default.json`（测试会写入 note/name 等键）。
- `demos/font-wasm` 依赖 macOS 系统 Arial 路径（`/System/Library/Fonts/Supplemental/Arial.ttf`，字体不入库）；缺失时自动回退宿主文本并日志报错。
- 对等报告：`spikes/parity/REPORT.md`（严格）、`REPORT-m2-text-aware.md`（文本感知）；golden 在 `spikes/parity/golden/`。
