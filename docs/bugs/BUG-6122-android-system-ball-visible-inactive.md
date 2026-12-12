## BUG-6122 · Android 可见但未获焦时应用外球进入应用内
- **报告**：2026-12-12（反馈 c4CbP9O2-f，查词页偶发两颗悬浮球）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/floating_ball/app_floating_ball_host.dart:658-680,870-878` 在后台把前台状态置为 false，inactive 继承旧值。`floating_ball_config.dart:60-70` 再直接按这个值决定 Android 系统球要不要让位。主界面回到可见但暂未获焦的 inactive、没有后续 resumed 时，Flutter 球已画出，应用外球仍未隐藏。
- **[x] ① 已修复** — 直接按当前窗口状态决定让位，Android 在 resumed 和 inactive 让位，hidden、paused、detached 和画中画不让位。保留场景按钮与开关门控，桌面仍只认 resumed，权限重查与自动恢复保持原有时机。
- **[x] ② 已加自动化测试** — `fushi/test/floating_ball/system_ball_yield_test.dart` 覆盖从后台回到 inactive 不再收到 resumed、宿主重建、画中画、开关和桌面状态。
- **备注**：未在 Android 设备复测。WebView 是反馈人描述的可能触发点，未确认为唯一触发源。
