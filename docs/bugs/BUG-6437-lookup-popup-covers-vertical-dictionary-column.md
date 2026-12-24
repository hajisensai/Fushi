## BUG-6437 · 从竖排词典正文里点词，弹窗压住正在读的那一列
- **报告**：2026-12-24（用户：弹窗识别一下横排和竖排弹出）
- **真实性**：✅ 真 bug。落位函数 `calcPopupPosition`（`fushi/lib/src/pages/implementations/dictionary_popup_layer.dart`）早就支持竖排避让，但只有阅读器的顶层弹窗给它排向：`DictionaryPageMixin._calcMixinPopupPosition` 恒横排，`base_source_page.dart` `_layerVerticalWriting` 对嵌套层恒横排，前提「弹窗内容恒为横排」在支持竖排词典后不成立。沙箱正文的点词消息还只带点击坐标、宽高为 0，弹窗连该避开多大一块都不知道。
- **[x] ① 已修复** — 点词消息带上被点那个字的框与它的排向（`selection.js` `getSelectionRect`、`popup.js` 沙箱 `charRect`），记在 `DictionaryPopupEntry.verticalWriting` 上；两个弹窗家族的弹窗层、遮挡计算与搜索占位卡都按条目自带的排向落位。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_vertical_writing_wiring_test.dart`、`tools/browser-extension/dict-script-sandbox.test.js`（排向随矩形带给宿主）。
- **备注**：横排词典照旧弹在上下；阅读器顶层照旧跟书的排向。
