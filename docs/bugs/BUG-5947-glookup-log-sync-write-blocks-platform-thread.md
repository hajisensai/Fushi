## BUG-5802 · 查词卡关闭时日志同步写文件，阻塞平台线程并延迟查词恢复
- **报告**：2026-11-29（用户：游戏制卡后要卡住一段时间才能继续查词；作者一直没有修）。
- **真实性**：✅ 真 bug。`3.4.2-debug.33327` 在 ZATO 上复现：16:42:59 关闭查词卡后，
  native 记录 `main-thread stall: ongoing ms=3052`，16:43:07 查词表面才从
  `suspended/mouseHookBusy/low_level_mouse_arm_failed:singleton_owned_by_other_hwnd`
  恢复为 `visible/visible`，总计 `held_ms=21438`。
  `hang-20464-24472906.dmp` 与安装包 build-id 一致（`03e5e9f4b3e00d6cc3a031b188f6d9ea`）；
  主线程栈落在 `global_lookup_log.dart:72` 的 `writeAsStringSync`，调用方为查词卡真正的
  dismiss 回调 `_onOverlayHidden`。日志文件当时约 14.25 MB，逐行同步打开 / 追加 / 关闭
  碰到瞬时文件锁时直接把 UI/平台线程停住，重武装消息也只能排队到恢复后处理。
- **[x] ① 已修复** — `glog` 改为有界、串行、异步写盘队列：调用方只格式化并入队，
  文件检查、轮转、追加全部异步执行；写盘失败仍只吞日志自身错误。队列上限 4096 行，
  拥塞时丢最旧诊断并写 `glog: dropped N oldest pending lines`。新增
  `flushGlookupLog()`，反馈附件摘查词诊断前先等尾部落盘；反馈日志汇总接口改为异步，
  普通反馈 mock 继续兼容同步返回。
- **[x] ② 已加自动化测试** —
  `fushi/test/lookup/global_lookup_log_test.dart`：逐行追加、16 MB 轮转、超长行截断、
  慢写盘时 `glog` 立即返回、4096 行积压与丢弃摘要；
  `fushi/test/lookup/global_lookup_log_nonblocking_guard_test.dart`：源码守卫，禁止日志实现重新
  出现 `writeAsStringSync` / `existsSync` / `lengthSync` / `renameSync` / `deleteSync`；
  `fushi/test/feedback/feedback_gal_lookup_log_test.dart`：反馈读取前 flush 能拿到尚未落盘的
  最新诊断行。相关反馈服务、脱敏、视频诊断、数据位置环和退出摘要测试同批通过。
- **验证**：隔离版在 ZATO 上完成连续查词、制卡、关闭和继续查词；用户确认没有再次出现
  此前十几秒的可见冻结。日志记录 10 次制卡请求、15 次查词卡关闭；另有 1 次 1095 ms
  的平台线程停泵采样，但未生成 dump，也没有延续到原来的数秒 / 二十秒恢复等待。
- **关联**：上游 issue #2948；该 issue 还包含独占全屏主窗唤前台问题，本修复只处理查词
  表面延迟恢复，不宣称解决另一条路径。
