## BUG-6297 · iOS / macOS 系统通知权限从未申请，「系统通知」开关打不开
- **报告**：2026-12-22（反馈 `dokreaBmj-`：iOS 上更新提醒的系统通知打不开，系统设置里也没有 Fushi）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/updates/local_update_notifier.dart` 的 `_initialise`：把插件 `initialize` 的返回值当「初始化成没成」）
- **[x] ① 已修复** — Apple 上 `initialize` 不抛异常即就绪，授权只看 `checkPermissions` / `requestPermissions`；其余平台口径不变。初始化、查询、申请的失败原因写进应用日志的诊断段，不再只有 `debugPrint`
- **[x] ② 已加自动化测试** — `fushi/test/updates/local_update_notifier_test.dart`「BUG-6297」组：iOS、macOS 各一条，模拟插件按原生口径回 false，断言之后仍会发出 `requestPermissions` 且通知能发；另断言初始化与查询不弹框（BUG-2498）
- **备注**：没有在 iOS / macOS 真机上确认授权弹窗出现，待复测

### 根因

BUG-2498 之后初始化不得弹权限框，三个 `request*Permission` 都传 false。
flutter_local_notifications 20.1.0 的 Darwin 实现让 `initialize` 顺带走
`requestPermissionsImpl`，返回的是授权结果；一项都没要时直接回 false（iOS 插件 .m:500-505、
macOS 插件 .swift:549-552）。`_ready` 因此恒为 false，`requestPermission` 第一行就返回，
系统授权请求从未发出，系统设置里也就没有 Fushi 的通知条目。同一个后端的反馈回复提醒、
收听提醒、远程推送登记都经 `ensureReady`，一并受影响、一并修好。
