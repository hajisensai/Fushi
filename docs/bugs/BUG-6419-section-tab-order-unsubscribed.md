## BUG-6419 · Apple 库页读「页签顺序」却没订阅，改了顺序画面停在旧值
- **报告**：2026-12-24（#5496 合入后离屏实看合集页截图时发现）
- **真实性**：✅ 真 bug。`AppleLibraryLayout`（`fushi/lib/src/pages/implementations/library_layout/apple/apple_library_layout.dart`）与 M3E 的 `_OrderableSectionTabs` 在 build 里读 `section_tab_order::<键>`，自己不订阅，靠宿主页整体跟着 AppModel 重建。宿主页收窄订阅后（书架页只订当前来源），别处改了顺序画面停在旧值，漏订审计在运行时报错。
- **[x] ① 已修复** — 订阅收进读的地方：`SectionTabOrderStore.changesOf` + `SectionTabOrderBuilder`，两套外壳都在它里面读；书 / 漫画 / 视频 / 游戏 / 音乐 / 网页各库页不必各自声明这些键。
- **[x] ② 已加自动化测试** — `fushi/test/pages/library_tab_order_subscription_test.dart`（Apple / M3E，宿主页故意不声明）。
- **备注**：
