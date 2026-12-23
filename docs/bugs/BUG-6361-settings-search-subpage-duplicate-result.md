## BUG-6361 · settings-search-subpage-duplicate-result
- **报告**：2026-12-18（用户：设置搜索「Lookup popup buttons」出两条一样的结果）
- **真实性**：✅ 真 bug。`fushi/lib/src/settings/settings_search.dart` `_flattenPageInto` 把导航行（`card_creation.popup_buttons.open`）与它打开的子页里的行都进索引；该子页只有一块自绘列表，`searchTitle` 写的就是页名（`settings_schema_card_creation.dart` `card_creation.popup_buttons.list`），于是同名结果出现两次。
- **[x] ① 已修复** — 按类修在索引器里：子页里与打开它的导航行同名的配置项 / 正文条目就是这一页本身，不再单独进索引；被折的行的说明、分区标题与选项标签都并进导航行（`SettingsSearchEntry.withFoldedRow`），搜它们仍能命中。
- **[x] ② 已加自动化测试** — `fushi/test/settings/settings_subpage_schema_test.dart`：合成子页的同名行折进导航行，它的说明 / 分区标题 / 标签仍可搜、别的行照常进索引；真实「查词弹窗按钮」导航行 + 子页搜页名只出一条。
- **备注**：
