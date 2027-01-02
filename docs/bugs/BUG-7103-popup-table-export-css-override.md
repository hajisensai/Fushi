## BUG-7103 · 词典表格制卡后撑破卡片、表头错位，词典自己的表格样式被默认样式压掉
- **报告**：2027-01-02（GitHub #6284；审查外部 PR #6394 时补出后半）
- **真实性**：✅ 真 bug。
  - 旧 `tools/popup/src/00-core.js` `applyTableStyles` 用正则给 `<table>/<th>/<td>` 再塞一个 `style` 属性，HTML 解析器只认第一个：词典自己的 `width`、`text-align`、`display:none` 全丢，隐藏列复活、列错位；外层也没有滚动容器，宽表撑破卡片。#6394 改成在 DOM 上合并单个 `style` 并包滚动容器。
  - 保留 class、随卡附词典 CSS 的两条路径（HTML/MDX 释义、`{popup-selection-html}`）把边框 / 内边距 / 粗体 / 对齐写成内联样式，没写 `!important` 的词典规则一律输给它。选区路径是 #6394 新引入的，HTML/MDX 路径一直如此。
  - 在表格里拖选时补回的是裸 `<table>`，词典按表格 class 写的规则（`.nlt td{…}`）命中不到。
- **[x] ① 已修复** — 内联的只剩宽度 / 折行护栏；默认外观改成随字段附的一段低特异性样式表（`exportedTableDefaultStyleTag`，规则取自 `STRUCTURED_CONTENT_EXPORT_STYLE`，排在词典 CSS 前面）。选区只给弹窗里本来就有默认外观的 `.gloss-sc-*`；HTML/MDX 只认自己的滚动容器，不波及同卡别的表格。拖选补回那张表自己的空壳。
- **[x] ② 已有自动化测试** — `fushi/test/anki/popup_table_export_cascade_test.dart`（真 Chrome 读计算样式，修复前 4 项红）、`tools/popup/popup-table-export.test.mjs`、`test/js/popup_anki_table_export.test.mjs`、`packages/fushi_anki/test/lapis_table_style_test.dart`。
- **备注**：对新制的卡片生效；已有卡片不变。Lapis 模板那段护栏只随新建的笔记类型进 Anki，启动迁移按设计不改用户已有模板。structured-content 的 `{glossary}` 仍按 Yomitan 的做法把规则内联（BUG-2825）。没有在真机 Anki 里复测。
