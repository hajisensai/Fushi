## BUG-6428 · 词典翻阅切换词条会闪：先露出一根底色柱子、字体突然切换、中间空白约半秒
- **报告**：2026-12-24（用户：「切换单词到时候还是会闪一下那个柱子」「还有字体渲染也会闪一下，一开始的字体会突然切换」）
- **真实性**：✅ 真 bug（根因 `fushi/assets/popup/popup.js`：`__dictSandboxKeepStatic` 先露出没清整页底色的静态副本、与整屏高的竖排 frame 并排；沙箱报出第一个高度就亮出，不等词典字体；`renderPopup` 先清空容器，新正文备好前整块空白，真 app 实测 0.36～0.5 秒）
- **[x] ① 已修复** — 正文在底色清好、字体就绪后才一次亮出（`__fushiArticleTrackBody`、沙箱 `whenFontsSettled`，上限 1 秒）；上一条由 `__fushiArticleHold` 原位留着，新正文亮出的同一刻撤掉
- **[x] ② 已加自动化测试** — 真 Chrome 逐帧断言：`fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 31（底色 / 并排）、32（字体）、33（无空白、位置与滚动不动）
- **备注**：没有 `Element.moveBefore` 的内核（WebKit、旧 Chromium）移动 frame 会重新加载，带脚本的词典切换时仍有短暂空白，但不露柱子、不换字体；内核都支持后此分支可删。
