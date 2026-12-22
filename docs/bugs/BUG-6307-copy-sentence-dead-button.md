## BUG-6307 · 「复制当前句」按钮在多数查词界面点了没有内容
- **报告**：2026-12-22（#5376 审查登记，报告里编号 6264）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/dictionary_page_mixin.dart` 的 `buildNestedPopupLayer` 总是接上 `onCopySentenceFromPopup`，而它只读 `favoriteLookupContext`；网页视频、悬浮字幕、文本钩子、复习卡、手机遥控都没有覆写它，所以按钮照画、点了只提示没有句子。首页结果区和应用外查词窗则一直没接。阅读器那条链（`base_source_page.dart`）没有句子时同样画出空按钮。
- **[x] ① 已修复** — 逐层取句收在 mixin 一份实现（`sentenceForPopupLayer`）：先用这一层从释义里点词时的那一句，否则用宿主的 `popupBaseSentence`，宿主只提供这一个值。所有接线都经 `PopupSentenceBridge.copyHandlerOf`，取不到句子就给 null，弹窗不画按钮。各宿主的嵌套查词补传被点处那一句。
- **[x] ② 已加自动化测试** — `fushi/test/pages/copy_sentence_layers_test.dart`：逐层取句、无句子时回调为 null，以及所有接线点都经 `copyHandlerOf` 的源码守卫。
- **备注**：取自 PR #5421，原实现在六个宿主里各抄一份逐层取句，这里收成一份。制卡例句和收藏行为不变。目录里「和原句有关」的标记读同一个来源，这些界面上也随之生效。
