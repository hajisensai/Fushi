# 阅读器调试

> [CLAUDE.md](../../CLAUDE.md) 的子文档。当前 EPUB 阅读器路径与调试约定。

## 当前阅读器构成

- 页面：`fushi/lib/src/pages/implementations/reader_fushi_page.dart`，类 `ReaderFushiPage`（3242 行主体 + `reader_fushi/` 下 8 个域 part 文件 `audiobook` / `caret` / `chrome` / `lookup` / `lyrics` / `mining` / `navigation` / `webview`，共 9583 行：WebView 拦截 + JS 分页引擎 + 有声书同步）。
- source：`fushi/lib/src/media/sources/reader_fushi_source.dart`，类 `ReaderFushiSource`。
- JS / CSS：`fushi/lib/src/reader/` 下 `reader_pagination_scripts.dart`、`reader_content_styles.dart`、`reader_selection_scripts.dart`、`reader_caret_scripts.dart`。
- **JS 桥接全局叫 `window.fushiReader`**（2026-08 已从旧名 hoshiReader 改名；其余 hoshi 前缀运行时符号已在 W5 批次清完）；字级焦点用 `window.fushiCaret` + Dart `ReaderCaretRouter`。
- 当前阅读器问题**不要**去上游 ttu fork 仓库改。

## 开章：引擎脚本下发与只排一次版

- 引擎（`fushi/assets/reader_engine/`，由 `ReaderEngineBundle` 按 view mode 装配）是拦截域下的静态脚本 `/reader-engine/<mode>.<内容哈希>.js`，章节 HTML 的 `<head>` 用 `defer` 引用；装章注入批只带配置和 `install`。不经样式化管线下发的文档（SVG spine、错误页、下发后换了 mode）以及脚本 404 / 空响应 / 语法错的文档，在批里带引擎段补发。判据是文档自己的 `window.__fushiEngineId`（引擎全文执行完才写，值含内容哈希）：注入批先核对它，不符就一段都不执行并回 `engineMissing`，Dart 再发一次带源码的（`injectReaderChapterEngine`）。
- `#fushi-cloak` 平时由引擎摘；引擎没装上或恢复失败时由宿主发 `ReaderChapterHead.revealScript` 摘，不留空白页。
- 章节 HTML 的缓存里只有占位（`ReaderChapterHead.cachedStart`），窗口几何与引擎 URL 在**下发时**才填（`ReaderChapterHead.splice`）；别把几何写进缓存那一半。
- 根元素上的几何变量只由 `geometry.js` 写，`<head>` 里正文解析之前先写一次，引擎再写同样的值时跳过。改根上任何一个可继承变量都会让整章重算样式，新增变量先想清楚谁读它；图片上限走 `R.imageBox` 的规则，不写根元素。
- 开章路径上不要写完样式再读几何。守卫：`chapter_open_layout_test.dart`（真 Chrome 数 LayoutCount）。

## TTU 命名残留 vs 迁移代码

- `reader_ttu` key、`setTtu*` 方法、`ttuBookId` 列、`ttu_*` i18n 只是**旧数据兼容残留**，不代表还有 TTU 阅读器。改这些 key/方法名前，必须先确认是否会破坏旧书籍、偏好、书签、阅读位置或迁移。
- 旧 TTU 迁移代码已移除（develop `90c37b472`：`TtuMigrationServer`、`TtuIdbReader`、`assets/ttu-ebook-reader` 均已删除）。当前阅读器渲染/交互问题按 reader_fushi 路径修。

## 调试约定

- 书页空白、图片缺失、间距异常、播放栏遮挡等渲染问题，先查布局、overlay、page margin、WebView 可视区域、正文内容区域、资源拦截和 `window.fushiReader` 状态；不要一上来假设是图片解码或缓存坏了。
- 有声书播放栏问题必须**同时**看 Flutter 控件边界和 WebView/正文边界。重点记录 WebView bounds、正文 TextView/Image bounds、播放栏按钮 bounds；正文延伸到播放栏区域下方就是布局 inset 问题。
- 还原/跳转/跟随音频问题优先检查真实 reader 状态和 cue 位置：`_currentChapter`、章节内 progress、保存的 `ReaderPosition`、当前句文本和 `window.fushiReader` 的恢复/分页状态。已有保存位置时，位置数据优先于归一化文本匹配，文本匹配只能做 fallback。
- 页面恢复问题重点看 `_readerContentReady`、`_restoreInFlight`、`onLoadStop`、`_navigateToChapter*()`、`window.fushiReader.restoreProgress()`、`_readerSetupScript` 和分页脚本；不要只看 WebView 有内容就断言恢复完成。
- 遇到 WebView renderer crash、资源 404、CacheStorage 或旧资源症状，要区分当前资源拦截、旧迁移资产和用户设备缓存；不要加 TTU dummy 文件或用清数据掩盖真实升级问题。
- 调试 DOM/JS 用 Chrome DevTools Protocol 或 WebView inspection 读 DOM、console、JS 变量和布局尺寸；截图只能证明视觉现象，不能替代 DOM/边界数据。

## 跨平台阅读控制界面

- 正文模式各平台共用顶部工具栏、左侧导航、右侧设置和底部阅读状态行。`readerDesktopChromeEnabled` 保留原符号名，但不再以操作系统限制启用；歌词模式继续使用独立文档控制界面。
- 顶部工具栏按可用宽度折叠次要动作。导航/设置侧栏避开系统安全区和键盘，有声书容器另由 `readerAudiobookUsesDialog` 决定：宽窗居中，手机全高底部面板。
- 窄屏将播放条与阅读状态分行，避免数字挤占播放按钮；无音频时不再预留旧底部设置栏高度。检查视觉高度、正文预留与安全区三者必须一致。
- `desktop_reader_chrome_shortcuts_itest.dart` 覆盖真实 Windows 宽/窄窗快捷键开关侧栏；它不能替代 Android/iOS 的系统安全区、软键盘和 WebView 真机验收。

## Headless Chrome 探针（真渲染、本机跑）

CI 跑不到真 WebView，分页 / 连续 shell 的落点、重锚、字号变化这类**真渲染**行为只能靠 `tool/reader_pitch_headless/*.mjs`（puppeteer-core + 本机 Chrome，`npm install` 一次装依赖，`CHROME_PATH` 可覆盖路径）。shell 自 2026-08 起是运行时工厂（`window.__fushiShells.<mode>(C)`），裸 shell 不能自举——探针必须吃 `reader_headless_shell_dump_test.dart` 写到 systemTemp 的**完整引擎产物** `fushi_engine_{paginated,continuous}.html`，在页面里按真实装配顺序 `window.__fushiInstallShell(C)` 安装（C 至少含 `vnMode / continuousMode / dartPageWidth / dartPageHeight / chromeTopInset / chromeBottomInset / initialCharOffset / initialProgress / initialFragment / sentenceAudioCues`），load 时自动 boot `initialize()`。范例：`font_shrink_reanchor_probe.mjs`（BUG-2205：改字号重锚后页首字不得越过锚字）、`visible_range_probe.mjs`（ReadUnitLedger：逐页 `fushiProgressDetails()` 的 `[start,end)` 单调且并集覆盖全章）、`audiobook_reveal_progress_probe.mjs`（BUG-2228：逐 cue `highlightSentenceAudioCue(id, true)` 后 cue 首字落在回传 `[start,end)` 内；引擎产物不含 setup 脚本的 `__fushiApplyReaderMargins`，探针须桩掉它）。仍读旧 `fushi_shell_*.html` 的老探针需要按同样方式改造后才能跑。连续模式触摸手势（BUG-4239）：`continuous_diagonal_pan_probe.mjs` 复现 Chromium 对单轴 `touch-action` 的斜滑整段丢弃，`continuous_touch_controller_probe.mjs` 用 CDP 真触摸验斜滑补位与三档切章阻尼；两者都要 `--overscroll-history-navigation=0`，否则横向手势会触发 Chrome 的历史后退把页面换成 about:blank。连续模式章节无缝衔接（R7k887yaJI ③，设置开关默认关，设计见 [2026-11-07-continuous-seamless-chapters-design.md](../specs/2026-11-07-continuous-seamless-chapters-design.md)）：`continuous_seamless_chapters_probe.mjs` 吃 `fushi_full_engine_continuous.js`（完整注入引擎，不是裸 shell），4 章同源服务，横排 / 竖排验邻章挂载与晋升时视口不动、索引只覆盖活动章、ack 前进度为 null、真触摸滚过章界晋升、开关关闭时没有宿主。调这个功能时注意：邻章在 `<fushi-seamless-chapter>` 的 shadow root 里，`document.body` 上的查询看不到它们；活动章号看 `window.__fushiSeamless.activeChapter`，与 Dart `_currentChapter` 由 `onSeamlessChapterActivated` / `ack` 同步。

## 有声书跟读方式（反馈 tUJsiLpL9d）

- 分页「跨页句子」（偏好 `audiobook_page_split_follow`，默认 `page_edge`）：跟读揭示走 shell 的 `revealAudioCue`，翻页**之前**按落点页量出跨页分界（`audioCuePageSplit`）；Dart（`audiobook.part.dart` `_armAudioCuePageEdge`）按字数比例（有逐 token 时间就用）换成 cue 时刻，挂在播放 tick 的句内观察（`AudiobookPlayerController.setCueEdgeWatch`）上，到点调 `revealAudioCueTail` 翻到后半截页。`_audioTail` 让同一句再揭示时停在后半截页，音频回到分界之前由 Dart `dropAudioCueTail` 作废。
- 分页「按行推进」（同一偏好的第三个值 `line_advance`，拍板 WAOxWX1qp3，经 `C.audiobookPageLineAdvance` 下发、可热更新，默认不开）：当前句没整句落在本屏时不翻整页，只让出装得下它的最少行数（`mode_paginated.js` `_advanceAudioCueLines`）。**页网格不动**，动的是正文流相对页网格的起点：正文流里垫一个前导块（`#fushi-flow-lead`，块向尺寸 `--fushi-flow-lead` = 行数 × 行距，行数记在 `_flowLeadRows`，取值 `[0, 一屏行数)`，减到负数绕回一屏、视口跟到下一页），所以 `alignToPage` / 相位 / 页步 / 恢复（按字符偏移）/ 手动翻页全部照旧，只是「哪一行是页首」变了；改前导后 `paginationMetrics` 作废、窄条层重画。前导块垫在第一次挪行时新屏首行所在块的前面（`_flowLeadHost`；垫在章首的话插图页的强制分页之后前导无效），锚字跑到它前面或它落在新屏首行之后时拆掉重垫。前提是正文按行填页：这种方式下 Dart 发的分页样式让段落可跨页、孤行寡行各 1（`ReaderContentStyles.css(paginatedLineFlow: true)`；其余方式段落也可跨页，但每页至少留 2 行，见 `paginatedFlowCss`）。行数只在行距均匀时精确，所以每挪一步按新排版重量、不够再挪；连着三步没有进展就拆掉前导、退回整页翻。一屏装不下的长句剩余部分仍走上一条的句内观察（`revealAudioCueTail` 同样按行挪）。动效：单栏屏播行移快照动画（`part_page_turn.js` `turnLinesAnimated`，旧 / 新快照同步平移 + 新快照淡入），多栏 / 竖排对开淡入；与整页跟读淡入一样，落位前有人读几何（如 `paginationMetrics` 还没建）就退化成瞬时，这时 Dart 紧接着取的跨页分界是按旧排版预估的（`_predictSplitAfterAdvance`），落位后再按真实排版换掉。前导只活在本章文档里，不落库。调试时看 `window.fushiReader._flowLeadRows` 与 `document.getElementById('fushi-flow-lead')`。
- 连续「跟随滚动」（偏好 `audiobook_scroll_follow`，默认 `line_align`，经 `C.audiobookLineAlignFollow` 下发、可热更新）：整句在正文带内不滚，否则把句首行框起始边对齐正文起始边（`_lineAlignAudioCue`）；`margin` 是旧的 15% 边距跟随。
- 真 Chrome 回归：`test/reader/audiobook_follow_style_test.dart`（横排 / 竖排 × 分页 / 连续，另有按行推进 × 有无翻页动效）。

## 平台特例

- **Windows WebView2** 阅读器/字级焦点本身不坏；caret 测试失败常因书架里残留 lyrics-mode 旧书 → seed/打开一本全新分页书（`book_entry_fushi://book/<id>`）复测。
- 桌面端 debug 跑断言（release 不报），注意 `Expanded`-in-trailing 类布局陷阱。

## 手工验证清单

阅读器手工验证至少覆盖：封面图片页、长文本竖排页、有声书播放栏显示时的底部正文、播放/暂停、上一句/下一句、跟随音频跳转、章节开头/末尾跨章节、导入后首次打开、重启 App 后恢复位置。
