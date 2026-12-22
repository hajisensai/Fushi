## BUG-6299 · Glance 的 trampoline Activity 被空 Intent 拉起导致进程崩溃
- **报告**：2026-12-22（反馈 `axF_VN2E57` 的崩溃日志：后台约一小时后 `InvisibleActionTrampolineActivity` 抛 `IllegalArgumentException`）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/build.gradle:455` 的 `glance-appwidget:1.1.1` 把两个用不到的 Activity 合并进 manifest）
- **[x] ① 已修复** — `AndroidManifest.xml` 对 `ActionTrampolineActivity`、`InvisibleActionTrampolineActivity` 声明 `tools:node="remove"`
- **[x] ② 已加自动化测试** — `fushi/test/android/glance_trampoline_activity_guard_test.dart`：没有列表型小组件时两条移除声明必须在；用上 `androidx.glance.appwidget.lazy` 后必须恢复
- **备注**：是谁发的空 Intent 没有证实（两个 Activity 都是 `exported=false`，设备是第三方 ROM）。没有在真机上逐个点小组件复测

### 根因

`ActionTrampolineKt.launchTrampolineAction` 在 Intent 没带 `ACTION_INTENT` 时直接抛异常。
核对 1.1.1 字节码：指向这两个 Activity 的 Intent 只由 `applyTrampolineIntent` 生成，唯一调用方
是 `ApplyActionKt.getFillInIntentForAction`，只在 `isLazyCollectionDescendant` 时走到，也就是
列表型小组件的条目点击。本 app 的小组件都不是列表型，普通点击走 `PendingIntent`，用不到
这两个入口，留着只会崩。
