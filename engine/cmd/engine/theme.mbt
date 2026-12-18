// theme.mbt — C99 hn_theme.c 的主题基座（dark/light + 组件基类）注入为最前面的 author 样式表。
// 与 C99 同源：页面声明 <meta name="hn-theme" content="dark|light"> 时生效。

let dark_css =
  #|:root, body { --accent: #4f7cff; --accent-2: #7a9bff; --bg: #0f1218; --card: #171c26;
  #|  --line: #262e3d; --ink: #e8eaf0; --dim: #8a93a8; }
  #|html, body { margin: 0; width: 100%; height: 100%; background: var(--bg); color: var(--ink);
  #|  font-size: 13; line-height: 1.55; }
  #|h1 { font-size: 20; font-weight: 700; margin: 14 0 8; }
  #|h2 { font-size: 16; font-weight: 700; margin: 12 0 6; }
  #|h3, h4, h5, h6 { font-size: 14; font-weight: 700; margin: 10 0 5; }
  #|p { margin: 0 0 10; color: #b6bfd0; line-height: 1.6; }
  #|ul, ol { margin: 6 0; padding: 4 0 4 24; }
  #|li { margin: 3 0; color: #b6bfd0; }
  #|strong { color: var(--ink); }
  #|code { font-size: 12; border-radius: 4; padding: 1 5; background: #4f7cff1f; color: #9ec1ff; }
  #|blockquote { border-left: 3 solid var(--accent); padding: 8 12; margin: 10 0;
  #|  color: var(--dim); background: #4f7cff0f; }
  #|hr { border-color: var(--line); }
  #|a { color: var(--accent); cursor: pointer; }
  #|pre code { background: #10151f; color: #c9d4e8; font-size: 12; }
  #|.tok-c { color: #6f9c7d; }
  #|.tok-s { color: #d9a76a; }
  #|.tok-k { color: var(--accent-2); }
  #|.tok-n { color: #7fd0c0; }
  #|.tok-b { color: #c79bf0; }
  #|.json-brace { color: #8a93a8; }
  #|.json-head { background: #ffffff0a; }
  #|.json-err { color: #ffb4ad; background: #ff5f5718; }
  #|.json-more, .json-ellip { color: var(--dim); }
  #|.csv-head th { background: #ffffff08; }
  #|.csv-more td { color: var(--dim); }
  #|th, td { border-color: var(--line); }
  #|th { color: var(--ink); }
  #|input:not([type=checkbox]):not([type=radio]), textarea { background: #10151f; }
  #|.sysbar { background: #232733; }
  #|.sk { background: #ffffff12; }
  #|.card { box-shadow: 0 2 10 rgba(0, 0, 0, 0.25); }
  #|.card:hover { border-color: #3a4560; }
  #|

let light_css =
  #|:root, body { --accent: #2f6bff; --accent-2: #5b8bff; --bg: #f5f6f8; --card: #ffffff;
  #|  --line: #e2e5eb; --ink: #1c2027; --dim: #6b7386; }
  #|html, body { margin: 0; width: 100%; height: 100%; background: var(--bg); color: var(--ink);
  #|  font-size: 13; line-height: 1.55; }
  #|h1 { font-size: 20; font-weight: 700; margin: 14 0 8; }
  #|h2 { font-size: 16; font-weight: 700; margin: 12 0 6; }
  #|h3, h4, h5, h6 { font-size: 14; font-weight: 700; margin: 10 0 5; }
  #|p { margin: 0 0 10; color: #4a5262; line-height: 1.6; }
  #|ul, ol { margin: 6 0; padding: 4 0 4 24; }
  #|li { margin: 3 0; color: #4a5262; }
  #|strong { color: var(--ink); }
  #|code { font-size: 12; border-radius: 4; padding: 1 5; background: #2f6bff14; color: #1d4fd7; }
  #|blockquote { border-left: 3 solid var(--accent); padding: 8 12; margin: 10 0;
  #|  color: var(--dim); background: #2f6bff08; }
  #|hr { border-color: var(--line); }
  #|a { color: var(--accent); cursor: pointer; }
  #|pre code { background: #eef1f5; color: #333a46; font-size: 12; }
  #|.tok-c { color: #5d8a6a; }
  #|.tok-s { color: #a05a2c; }
  #|.tok-k { color: var(--accent); }
  #|.tok-n { color: #0e7c6b; }
  #|.tok-b { color: #7a3fb8; }
  #|.json-brace { color: #8b93a3; }
  #|.json-head { background: #00000007; }
  #|.json-err { color: #b42318; background: #ff5f571a; }
  #|.json-more, .json-ellip { color: var(--dim); }
  #|.csv-head th { background: #00000005; }
  #|.csv-more td { color: var(--dim); }
  #|th, td { border-color: var(--line); }
  #|th { color: var(--ink); }
  #|input:not([type=checkbox]):not([type=radio]), textarea { background: #ffffff; }
  #|.sysbar { background: #e8eaef; }
  #|.sk { background: #00000010; }
  #|.ag-arg { background: #00000008; }
  #|.ag-out { color: #1a7f45; }
  #|.card { box-shadow: 0 1 6 rgba(16, 24, 40, 0.08); }
  #|.card:hover { border-color: #c9cfd9; }
  #|

let base_css =
  #|.card { background: var(--card); border: 1 solid var(--line); border-radius: 12;
  #|  padding: 14; margin: 0 0 10; transition: 180ms; }
  #|.btn { background: var(--accent); color: #ffffff; padding: 8 14; border-radius: 8;
  #|  font-weight: 600; font-size: 12; text-align: center; transition: 160ms; cursor: pointer; }
  #|.btn:hover { background: var(--accent-2); }
  #|.btn:active { opacity: 0.85; }
  #|ææ¬æ¡input:not([type=checkbox]):not([type=radio]), textarea { border: 1 solid var(--line); border-radius: 8; padding: 7 10;
  #|  color: var(--ink); font-size: 13; }
  #|input:focus, textarea:focus { border-color: var(--accent); }
  #|input[type=checkbox], input[type=radio] { margin: 0 3 0 1; }
  #|.cap { color: var(--dim); font-size: 11; font-weight: 700; letter-spacing: 0.5; margin: 0 0 7; }
  #|.sub { color: var(--dim); font-size: 11; }
  #|.row { display: flex; gap: 8; }
  #|.grid { display: flex; gap: 8; }
  #|.sk { height: 9; border-radius: 4; margin: 4 0; }
  #|.syshead { color: var(--ink); font-size: 12; font-weight: 700; margin: 0 0 4; }
  #|.sysrow { display: flex; padding: 3 0; }
  #|.sysk { color: var(--dim); font-size: 10; width: 46; }
  #|.sysv { color: var(--ink); font-size: 12; font-weight: 600; }
  #|.sysbar { height: 4; border-radius: 2; margin: 6 0 3; }
  #|.sysfill { height: 100%; border-radius: 2;
  #|  background: linear-gradient(90deg, var(--accent), var(--accent-2)); transition: 400ms; }
  #|.ag { border-left: 2 solid var(--line); padding: 0 0 0 10; margin: 0 0 9;
  #|  animation: up 240ms; }
  #|.ag-head { display: flex; align-items: center; gap: 6; margin: 0 0 3; }
  #|.ag-dot { width: 6; height: 6; border-radius: 3; background: var(--dim); }
  #|.ag-kind { font-size: 10; font-weight: 700; color: var(--dim); letter-spacing: 0.4; }
  #|.ag-name { font-size: 11; font-weight: 700; color: var(--ink); }
  #|.ag-status { font-size: 10; font-weight: 700; }
  #|.ag-status.ok { color: #3ecf6f; }
  #|.ag-status.err { color: #ff5f57; }
  #|.ag-meta { margin-left: auto; font-size: 9; color: var(--dim); }
  #|.ag-body { font-size: 12; color: #b6bfd0; line-height: 1.55; }
  #|.ag-arg { font-size: 11; color: var(--dim); background: #ffffff0a; border-radius: 5;
  #|  padding: 3 7; margin: 0 0 3; }
  #|.ag-out { font-size: 11; color: #8fd4a8; }
  #|.ag-thumb { border: 1 solid var(--line); border-radius: 8; overflow: hidden;
  #|  display: inline-flex; }
  #|.ag-cap { font-size: 10; color: var(--dim); margin: 4 0 0; }
  #|.ag-think { border-left-color: #8b6bff; }
  #|.ag-think .ag-dot { background: #8b6bff; }
  #|.ag-text { border-left-color: var(--accent); }
  #|.ag-text .ag-dot { background: var(--accent); }
  #|.ag-tool { border-left-color: #f5b73d; }
  #|.ag-tool .ag-dot { background: #f5b73d; }
  #|.ag-image { border-left-color: #3ecf6f; }
  #|.ag-image .ag-dot { background: #3ecf6f; }
  #|.stream { overflow: scroll; padding-right: 2; }
  #|

pub fn theme_css_for(theme : String) -> String {
  if theme == "dark" {
    dark_css + "\n" + base_css
  } else if theme == "light" {
    light_css + "\n" + base_css
  } else {
    ""
  }
}
