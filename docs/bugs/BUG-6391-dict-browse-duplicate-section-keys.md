## BUG-6391 · 词典翻阅索引页同名分段共用一个 key，报 Duplicate keys
- **报告**：2026-12-23（BUG-6414 的真 app 实测中发现，Genius 英和）
- **真实性**：✅ 真 bug。原生 `HeadwordBrowser::sections`（`headword_browser.cpp`）按连续 rank 区间返回分段，同一种文字在码点上分几段时（记号、汉字等）桶名会重复，这是设计内的；`dict_browse_widgets.dart` 的 `_SectionCell` 只拿桶名当 key，同一个 `Wrap` 里出现重复 key。
- **[x] ① 已修复** — key 与分段列表的进场重播键都带上 `startRank`。
- **[x] ② 已加自动化测试** — `fushi/test/pages/dict_browse/dict_browse_widgets_test.dart`「索引：同名的桶各画一格」。
- **备注**：翻阅开关 `kDictBrowseFeatureEnabled` 关闭期间用户碰不到。
