## BUG-6123 · Android 截屏识字空回调丢帧及识别期间重入
- **报告**：2026-12-12（反馈 9GdLm4zNR8，Android 悬浮球截屏识字失败或没有反应）
- **真实性**：✅ 真 bug。修复前 `fushi/android/app/src/main/java/app/fushi/reader/ScreenOcrService.java:480-497` 每次回调先关闭手中帧再调用 acquireLatestImage。后者会取走多帧，已经排队的下一次回调可能无帧，最终 `:633-652` 把有效采集报成失败。`:649` 还在定格时提前放回 Flutter 球，而 `ScreenCaptureRequestActivity.java:62,127-132` 要到流程结束才允许新请求。期间重新点击必被拒绝。确认框或服务启动抛错则只记 logcat。
- **[x] ① 已修复** — 将最新有效帧的所有权集中到 ScreenOcrFrameSlot，只有成功获得新帧才释放旧帧。保持三个缓冲槽和原有采集时限。应用内外球在流程释放时一起恢复，Flutter 防止退场重入。系统确认框和录屏服务启动出错显示失败，用户取消仍安静退出。
- **[x] ② 已加自动化测试** — `fushi/android/app/src/test/kotlin/app/fushi/reader/ScreenOcrFrameSlotTest.kt` 覆盖多次通知、空回调、替换与释放，`fushi/test/floating_ball/screen_ocr_launch_latch_guard_test.dart` 检查采集与流程结束接线。
- **备注**：截图确认有系统失败提示。上传日志只记录到一次本机模型耗时 9777ms、返回一行，未含失败那次的原生异常。以上为确定的代码缺陷，尚不能确定该设备命中哪条路径，未在设备上复测。
