## BUG-6168 · 取词前向扫描把 HTML 里会折成空格的源码换行当终点，跨行短语 / 断词查不到
- **报告**：2026-12-15（用户：英语查词问题核实清单第 3 条）
- **真实性**：✅ 真 bug。EPUB 源文件常把段落硬换行（Gutenberg 约 70 字一行），`white-space: normal` 下屏幕上是一个空格，
  DOM 文本里却是 `\n`；`\n` / `\r` 在 `scanDelimiters` 里，前向扫描一撞上就停：`look` 换行 `forward to` 只送出 `look`，
  `well-` 换行 `known` 只送出 `well-`。根因 `fushi/assets/popup/selection.js:840`、`fushi/assets/reader_engine/selection.js:3287`
  的 `if (this.isScanStop(char)) break;` 不看换行在当前 CSS 下是否会被折叠。
- **[x] ① 已修复**（2b449dd0806）— 两份 selection.js（popup 真源 + 两份浏览器扩展镜像逐字节同步、阅读器 / 漫画用的 reader_engine）新增
  `collapsesSegmentBreaks`（`whiteSpaceCollapse` 优先，否则 `whiteSpace` 为 normal / nowrap）：折叠上下文里一串空格 / 制表 /
  换行按一个词间空格跨过，桥接条件与 BUG-1773 相同（本节点开头不桥接、空白后必须紧跟可扫字符、maxLength 硬上限）；
  pre / pre-wrap / pre-line 等保留换行的上下文、拿不到计算样式时照旧终止。查询串里的原样空白由引擎 BUG-6167 的
  `reflow_spaced_text` 折成一个空格、拼回 well-known。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/phrase_lookup_whitespace_bridge_bug1773_test.js` 的 `runCollapseSuite`（node 真执行
  popup 与阅读器两份 `selectFromPosition`，由同名 `.dart` 驱动进 CI）。
- **备注**：2026-12-15 真 app 复测通过（Windows 离屏集成 runner，WebView2，`fushi/integration_test/en_lookup_normalize_verify_itest.dart`，
  焦点驱动：键盘正文光标 Tab 逐字前移、Enter 查词；英语书 OPF `dc:language en`，查词语言 en）。paginated / continuous / vn
  三模式各一遍：源码里 `look`⏎`forward to` 的段落（white-space: normal）点 look，扫描串 `look\nforward to it.`、首条词头
  `look forward to`、高亮覆盖整个短语；`white-space: pre` 段落同一文本点 look，扫描串只有 `look`、词头只有 look（换行仍是终点）。
  runner 退出码 0、`+1: All tests passed!`。证据：`D:\fushi-wt\verify-evidence\pr5247-en-normalize-20261215\`
  （`en-normalize.json` 逐条记录扫描串 / 词头，`screenshots/en-lookup-<mode>-look-*.png` 为 CDP 抓的真实像素）。
  2026-12-15 WebKit 复测通过（Mac，macOS 27.2 真 app，WKWebView，`flutter test integration_test/en_lookup_normalize_verify_itest.dart -d macos`，系统语言 zh-Hans，同一份焦点驱动 itest，PR 头 e63b0eba26b）：paginated / continuous / vn 三模式 `look`⏎`forward to`（white-space: normal）扫描串 `look\nforward to it.`、首条词头 `look forward to`；`white-space: pre` 段扫描串只有 `look`、词头只有 look。退出码 0、`+1: All tests passed!`。证据：`D:\fushi-wt\verify-evidence\pr5247-en-normalize-mac-20261215\`（`en-normalize.json`、`screenshots/en-lookup-<mode>-look-*.png`、`command.log`）。
