## BUG-5753 · popup-host-state-key-kind-guard
- **报告**：2026-12-02（来源：PR #4781 复审 nit，架构重构第 3 批 F5a）
- **真实性**：✅ 真缺口（潜在 bug，当前无已知错分）。`PrefKind.crossProcessState` 的判据「读它的 getter 会在 `initialiseForDictionaryPopup` 宿主上被调用」只写在注释里（`packages/fushi_core/lib/src/prefs/pref_key.dart:33-36`），没有守卫兜底：以后在 `:popup` / 悬浮词典 / 伴屏宿主上新读一把登记成 `PrefKind.state` 的键，写入不抬 `prefs_version`，弹窗进程拿着过期缓存值直到被杀，不会有测试变红。本 PR 已人工盘点现有三把 crossProcessState 键（`preferences_repository.dart` 767 / 1140 / 4384-4395）与抽查的 state 键，均分类正确。
- **[ ] ① 未修复** — 根本方案：在弹窗宿主上建 `PrefsCore` 时标记「跨进程读者」，`PrefsCore.rawOf` / `getUntyped` 在该模式下读到登记为 `PrefKind.state` 的键即断言（debug）+ 守卫测试；或静态收集 popup 宿主可达 getter 读的键对照 kind。前者需要在真实弹窗宿主跑一遍确认现存读点（迁移标记等自写自读的 state 键要么改类要么豁免），属跨模块改动，留给 F5 后续步。
- **[ ] ② 未加自动化测试** —
- **备注**：现有 `fushi/test/prefs/prefs_version_signal_classes_test.dart` 只钉了已知键的类别，不覆盖「新读点」。
