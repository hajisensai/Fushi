## BUG-6304 · 弹窗内搜索：同一段文字里命中两处时，后面的高亮抛错或标错位置
- **报告**：2026-12-22（#5376 审查登记，报告里编号 6257）
- **真实性**：✅ 真 bug。`fushi/assets/popup/popup.js` 的 `__fushiFindPaint` 逐个命中从前往后调 `__fushiFindWrapMarks`，后者用 `splitText` 切开文本节点。同一文本节点里第一处切完，后面命中记的偏移就越过了节点长度，抛 `IndexSizeError`，整轮高亮中断。在 `user-select: none` 的文字上（退回 `<mark>` 的路径）和不支持 `::highlight` 的 WebView 里必现。同一节点上别的命中若仍走 `::highlight`，它的 Range 也会指到被切开的节点。
- **[x] ① 已修复** — 包 `<mark>` 收成一份实现 `__fushiWrapTextNodePieces`：片段先按文本节点归组，每个节点内从后往前切；制卡选区高亮 `applyGlossarySelectionHighlight` 改用同一份。一个节点上只要有一处命中退回 `<mark>`，同节点的其它命中也一并走 `<mark>`。关闭搜索保持位置时，从 `<mark>` 往上找到不会被拆掉的宿主元素再定位。
- **[x] ② 已加自动化测试** — `fushi/test/dictionary/popup_toc_search_test.js` 的 `testMultipleMarksInSameTextNodeAndCloseAnchor`（由 `popup_toc_search_guard_test.dart` 执行）；测试用的假 DOM 补上 `splitText` 越界抛错，旧代码上变红。
- **备注**：取自 PR #5421。三份 `popup.js`（app、随包扩展、`tools/browser-extension`）保持逐字相同。
