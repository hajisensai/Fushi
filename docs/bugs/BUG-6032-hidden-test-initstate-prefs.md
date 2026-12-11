## BUG-6032 · 隐藏测试模式下 FushiReaderApp.initState 早于偏好装载同步读 prefs，app 起不来
- **报告**：2026-12-10（用户：用 Fushi 集成测试录制词典渲染时 develop 起不来）
- **真实性**：✅ 真 bug，根因 `fushi/lib/main.dart`（initState 内 `FushiToast.mineNoticeFilter = ref.read(preferencesRepositoryProvider).mineNoticeShown;`）：方法撕取当场求值 prefsRepo。正式启动用 `deferFirstFrame` 压首帧，initState 晚于 AppModel 装载；隐藏测试模式（FUSHI_TEST_HIDDEN）不压首帧，initState 先跑，抛 `PrefsNotLoadedError`，所有 Windows 集成测试启动即挂。
- **[x] ① 已修复** — 改成用到时再读的闭包 `(status) => ref.read(preferencesRepositoryProvider).mineNoticeShown(status)`（与同处 `prefs: () => …` 同口径）；闭包捕获了 ref，按 BUG-5604 用 `onTeardown` 在撤销时恢复默认的「一律显示」。
- **[x] ② 已加自动化测试** — `fushi/test/startup/initstate_prefs_lazy_read_guard_test.dart`（源码守卫：撤掉修复即红，修复后绿）。
- **备注**：设备复测：`integration_test/dict_render_survey_itest.dart` 在 develop 上完整跑通（86 本录制）。
