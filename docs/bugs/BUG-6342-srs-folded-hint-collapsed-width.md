## BUG-6342 · srs-folded-hint-collapsed-width
- **报告**：2026-12-22（验证 Apple 组件替换时在复习界面看到：「显示提示」按钮只有一个字宽，文字竖排）
- **真实性**：✅ 真 bug。`packages/fushi_anki/templates/fushi_card/styling.css` 的 `.fc-hint` 宽度上限写 `34em`，折叠态 `.fc-hint--folded` 又把本元素字号设成 0（用来藏掉提示原文的文本节点），34em 算出来是 0，标签每个字各占一行。挖空卡有提示时必现。
- **[x] ① 已修复** — 宽度上限改成与字号无关的 510px（= 34 × 15px，展开态外观不变），重新生成模板数据并登记旧版样式。
- **[x] ② 已加自动化测试** — `packages/fushi_anki/test/fushi_card_cloze_template_test.dart`：折叠态字号为 0 时，`.fc-hint` 的宽度不得使用随字号走的单位。
- **备注**：同一样式表里另一处 `font-size: 0`（`.fc-front-sentence--masked b`）没有宽度声明，不受影响。
