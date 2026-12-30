## BUG-6907 · MDX 词典标题被翻阅按钮挤成竖排
- **报告**：2026-12-30（应用内反馈 talmDnUqLO：电脑端查词页的 MDX 词典标题挤成竖排一列；Yomitan 词典重新导入后正常）
- **真实性**：✅ 真 bug。根因 `fushi/assets/popup/popup.js` 的 `__fushiEnsureBrowseBridgeStyle`（真源 `tools/popup/src/00-core.js`）：可翻阅词典（MDX）标题行多一颗带完整词典名的「在 X 中翻阅」按钮，`white-space: nowrap` 又没有 `min-width` / `overflow`，弹性布局里收不下去；长短文案按 `@media (max-width: 480px)` 即整个视口宽选，多列布局的卡片只有视口的几分之一宽，仍显示长文案。能收缩的只剩词典名，被压到 0 宽、一字一行，按钮还顶出标题行
- **[x] ① 已修复** — 文案按标题行自己的宽度选（容器查询，容器是 `summary`）；长文案放不下时先省略按钮、不挤词典名；标题行不足 240px 时只留 ↗，`title` / `aria-label` 仍是完整说明。`@media` 那条留给不支持容器查询的旧内核。扩展镜像已同步
- **[x] ② 已加自动化测试** — `fushi/test/dictionary/popup_browse_header_width_chrome_test.dart`（真 Chrome 跑真 popup.js / popup.css：无设计系统 / M3E / Apple / 墨水屏，有无位置条，卡宽 170～720px 逐档量词典名第一行字数与溢出；用修复前的 popup.js 跑全红）
- **备注**：改动是 CSS，真机未复测；macOS 13 以下的 WKWebView 没有容器查询，仍按视口宽选文案，但按钮已能收缩，不再把词典名挤没。
