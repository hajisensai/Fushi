## BUG-5652 · test/pages 之外的 popup.js node 测试各自另建 vm 宿主
- **报告**：2026-12-01（用户：架构重构 PR #4679 第九轮返修，收 SonarCloud 重复率红时盘点发现）
- **真实性**：✅ 真问题（测试基建重复，不是产品缺陷）。PR #4679 已把 `fushi/test/pages/` 下全部 popup node 测试收到一份宿主 `fushi/test/pages/_popup_dom_host.js`（真 DOM 语义的假元素 + 选择器子集 + 照 popup.html 的装载顺序），守卫 `fushi/test/pages/popup_dom_host_single_source_guard_test.dart` 钉住 test/pages 不再复制。其它目录还有 15 个测试各自 `vm.createContext` / `vm.runInNewContext` 起一套宿主：
  - `fushi/test/anki/exported_glossary_anchor_deeplink_test.js`、`glossary_selection_highlight_test.js`、`popup_selection_html_test.js`
  - `fushi/test/dictionary/popup_dark_retone_no_flash_test.js`、`popup_dict_label_long_press_no_toggle_test.js`、`popup_header_meta_stacked_test.js`、`popup_summary_mouse_focus_test.js`
  - `fushi/test/lookup/browser_extension_page_scroll_bug732_test.js`、`webkit_legacy_zoom_hit_bug4753_test.js`
  - `fushi/test/reader/popup_wheel_scroll_behavior_test.js`
  - `fushi/test/utils/misc/popup_asset_behavior_test.js`（自带 ~500 行 FakeElement / createPopupContext）、`popup_dict_css_atrule_scope_test.js`、`popup_dict_css_memo_test.js`、`popup_html_media_rewrite_test.js`
  其中一部分只切出 popup.js 的一段函数跑（不是整份），一部分整份装载但假 DOM 保真度各不相同；`popup_asset_behavior_test.js` 的 FakeElement 是最全的一套。
- **根本方案**：把共享宿主挪到 `fushi/test/support/popup_dom_host.js`（目录无关），以 `popup_asset_behavior_test.js` 的 FakeElement 与 `_popup_dom_host.js` 的选择器 / 树操作合成一份假 DOM；「切一段函数跑」的测试改成整份装载后经 `exports` 取函数（与生产同一装载顺序）；守卫扫描范围从 test/pages 扩到 `fushi/test/**/*.js` 里凡读 `assets/popup/` 源码的文件。
- **[ ] ① 未修复**（部分进度：已扩展 `_popup_dom_host.js` 增加 `loadDictMedia` / `loadDefinition`，并将 `anki/`（3 份）、`dictionary/`（2 份；另 2 份已走 `_popup_summary_host.js`）、`lookup/browser_extension_page_scroll_bug732_test.js`、`reader/popup_wheel_scroll_behavior_test.js`、`utils/misc/`（3 份）共 10 份测试收口到共享宿主；余项为合并 `popup_asset_behavior_test.js`、宿主迁至 `test/support/popup_dom_host.js` 及扩充守卫范围）—
- **[ ] ② 未加自动化测试** — 守卫扩面后即是自动化判据
- **备注**：Sonar 只对 PR 新增 / 改动行计重复率，本条这些文件 PR #4679 没碰，不影响该 PR 的质量门；但再改其中任何一个都会撞同一道门。
