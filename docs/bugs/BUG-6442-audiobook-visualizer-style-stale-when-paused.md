## BUG-6442 · 有声书歌词动画暂停时换样式，画面不刷新
- **报告**：2026-12-24（整合动画设置面板时查出）
- **真实性**：✅ 真 bug。有声书的样式 / 随机用单键 `prefs.set(PrefKey)` 写入，不触发 `PreferencesRepository.notifyListeners`；`fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart` 的覆盖层只监听整个仓库，暂停时没有别的重建来源，画面停在旧样式。
- **[x] ① 已修复** — 覆盖层另外订阅这两个键（`_lyricsVisualizerStyleChanges`），面板也用同一个监听源。
- **[x] ② 已加自动化测试** — `test/pages/music/music_visualizer_panel_test.dart`「点样式立即换」断言单键写入后绑定当场更新。
- **备注**：阅读器整页没有这条的 widget 测试，未在真 app 里复测。
