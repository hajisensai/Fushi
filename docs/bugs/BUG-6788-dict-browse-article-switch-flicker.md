## BUG-6788 · 词典翻阅切换词条会闪：先露出一根底色柱子、字体突然切换、中间空白约半秒
- **报告**：2026-12-24（用户：「切换单词到时候还是会闪一下那个柱子」「还有字体渲染也会闪一下，一开始的字体会突然切换」）
- **真实性**：✅ 真 bug（根因 `fushi/assets/popup/popup.js`：`__dictSandboxKeepStatic` 先露出没清整页底色的静态副本、与整屏高的竖排 frame 并排；沙箱报出第一个高度就亮出，不等词典字体；`renderPopup` 先清空容器，新正文备好前整块空白，真 app 实测 0.36～0.5 秒；`dict_browse_reader.dart` 每换一条就重挂 `FushiStaggeredEntrance`，新的还没到就把旧正文从透明重新淡入一遍）
- **[x] ① 已修复** — 正文在底色清好、字体就绪后才一次亮出（`__fushiArticleTrackBody`、沙箱 `whenFontsSettled`，上限 1 秒）；上一条由 `__fushiArticleHold` 原位留着，新正文亮出的同一刻撤掉；入场动效只在阅读区第一次出现时播
- **[x] ② 已加自动化测试** — 真 Chrome 逐帧断言：`fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 31（底色 / 并排）、32（字体）、33（无空白、位置与滚动不动）；入场见 `dict_browse_widgets_test.dart`「换词条不重播入场」
- **备注**：旧正文容器原地留下、另插一个新容器，frame 不换父节点，各内核同一条路径；场景 31～33 在 Mac 的 WKWebView（macOS 27.2）里也逐帧跑过。
