## BUG-2251 · VideoWatchTracker.dispose 在 dispose 里发起无人 await 的 DB 写
- **报告**：2026-09-07（用户：代码审查发现，非用户报告）
- **真实性**：✅ 真 bug（develop 既有欠账，不是 PR #1272 引入）。根因
  `fushi/lib/src/media/video/video_watch_tracker.dart:166` 的 `dispose()` 体是
  `unawaited(stop())`，而 `stop()` 会 `await _clock.stop()`（写 `study_segments`）+
  `_checkCompletion()`（写完成标记）+ `_persistCoverage()`（写覆盖并集偏好）。调用点
  `video_fushi_page.dart:3861` 的 `_watchTracker?.dispose()` 与
  `web_video_fushi_page.dart:476` 的 `unawaited(_watchTracker?.stop())` 都在页面
  `dispose()` 里——**这笔事务没有任何人持有它的 future**。
  两个后果：① widget 测试里 teardown 的 `db.close()` 与它互等（fake-async 在测试体
  结束后不再推进，事务续体永远不跑，drift 执行器锁不释放）——阅读三域的同形问题已在
  PR #1272 的 4 条漫画用例上确定性复现；视频侧目前只是恰好没有用例走到有脏段的 dispose。
  ② 生产上 app 退出时 `ExitFlushRegistry.flushAll()` → `db.close()` 与这笔在飞的写
  赛跑，最后一段观看时长可能丢。
  另注：`_checkCompletion()` 读 `_source`，而 `dispose()` 在 `unawaited(stop())`
  之后才 `_source = null`——异步续体跑到时 `_source` 多半已是 null，所以「dispose 时
  补一次完成判定」实际上早就不生效了，修复时按「不做」对齐即可，不是行为回退。
- **[x] ① 已修复** — 对齐阅读三域（PR #1272）的零 IO `detach()` + `ExitFlushRegistry.defer` 契约：
  - `VideoWatchTracker`（`fushi/lib/src/media/video/video_watch_tracker.dart`）新增可选 `deferWrite` 与零 IO、幂等的 `detach()`：同步取消采样器、补采离开前最后一段连续播放覆盖（`_sample(checkCompletion: false)` 不发起异步写）、摘除播放源监听并清 `_source`，随后调 `_clock.detach()` 并将待落盘覆盖并集与离开时刻 ≥90% 的完成上报交给 `deferWrite`；`dispose()` 改为委托 `detach()`，显式 await 路径继续使用 `stop()` / `close()`。
  - `video_fushi_page.dart`、`video_fushi/disc_menu.part.dart`、`web_video_fushi_page.dart` 与 `browser_video_study_bridge.dart` 统一向 `VideoWatchTracker`（及扩展桥的 `StudyClock`）注入 `deferWrite: ExitFlushRegistry.instance.defer`，`dispose()` / 换集 / 切原盘菜单全部改走 `detach()`；`video_fushi_page.dart` 正常退页（`_exitVideoPage`）将 `watchTracker.close()` 并入 `_remoteTeardown.track` 与 `ExitFlushRegistry.instance.defer`（保持 BUG-5012 远端客户端等待收尾语义且 `dispose()` 零 IO）；`web_video_fushi_page.dart` 在 `initState` 向 `ExitFlushRegistry` 登记 `_flushForExit`，`dispose()` 中以 `ExitFlushRegistry.instance.defer(_flushPosition)` 替代 `unawaited(_flushPosition())`。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_watch_tracker_test.dart`（BUG-2251 组：断言 `detach()` / `dispose()` 期间零 sink / coverage / 完成回调写、`ExitFlushRegistry.instance.flushAll()` 后学习段 + 尾段覆盖 + 离开时刻完成上报完整落盘，以及重复 `detach`/`dispose`/`close` 与 `stop` 后 `detach` 幂等性）；`fushi/test/media/video/video_study_clock_gate_test.dart`（BUG-2251 AST 源码守卫：锁定 `VideoWatchTracker.dispose`、`video_fushi_page.dart`、`disc_menu.part.dart`、`web_video_fushi_page.dart` 与 `browser_video_study_bridge.dart` 均走 `detach()` + `ExitFlushRegistry.instance.defer` 且 `dispose()` 无无人 await 的 DB 写）。
- **备注**：不变式一句话——**DB 写只有三个入口：tick 定时器、调用方持有 future 的
  `stop()` / `flushNow()`、进程退出 registry；`dispose()` 不是入口**。阅读三域
  （EPUB / 漫画 / PDF）已在 PR #1272 里按此收口，视频域是最后一处未收的。
