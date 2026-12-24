## BUG-6429 · dict-browse-appendix-flattened
- **报告**：2026-12-24（用户：「mdx好像很多附录都有问题比如明镜」，并附物書堂的附录页截图）
- **真实性**：✅ 真 bug。明鏡的索引栏把 5607 个特殊键（每个难读字、每条利活用索引各一页）平铺成附录，原书的「凡例 / 索引 / 一覧 / 付録」分组完全看不到；内部页面的标题直接显示 `MONOKAKIDO:99:File:…`。根因：`dict_browse_controller.dart` `_loadIndex` 只取引擎枚举的特殊键，没有读词典自带的目录页（`:about`、`付録（目次）`、`目次`），键名本身不带层次。同时「换词典」对话框在矮窗口溢出：`fushi_action_menu.dart` `showFushiActionMenu` 的面板没有滚动容器。
- **[x] ① 已修复** — 新增 `dict_browse_outline.dart` 解析目录页的列表，索引栏照原书分组列；只有一条「インデックス」的目录展开到下一层（漢辞海）；标题、上一页 / 下一页按目录走，没有词头的内部页面用页面自己的标题；没有目录页的词典仍列引擎认出的附录。动作菜单改为可滚，换词典改用下拉框。
- **[x] ② 已加自动化测试** — `fushi/test/pages/dict_browse/dict_browse_outline_test.dart`、`dict_browse_widgets_test.dart`「付録：词典自带目录时照原书分组列」、`fushi/test/widgets/fushi_action_menu_scroll_test.dart`
- **备注**：明鏡目录里的「コラム一覧」在 MDX 里指向没有转换出来的 `appendix/columns.plist`（引擎查这个键是 404），数据不在词典文件里，Fushi 补不出来，不列。
