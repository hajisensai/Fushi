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
- **[x] ① 已修复**（外部 PR #6014 起头，集成时改了做法）— 离开时照旧**当场写**，只让退出流程
  等在途写入：
  - `ExitFlushRegistry.track`（`fushi/lib/src/startup/exit_flush_registry.dart`）登记「已经发起、
    没人等」的写，`flushAll` 关库前等它们结束。不能用 `defer` 推迟：推迟到退出的旧续播点 / 旧
    覆盖并集会盖掉之后写进去的新值，中途崩溃则整段丢失，「看完」也迟到退出才上报。
  - 登记收在写入原语里，调用方不用记得：`VideoWatchTracker.stop`、`persistInBackground`
    （阅读页退出 `exitAfterPersist` 同走它）、`RemoteClientTeardown.track`、播放器的断点写。
  - `VideoWatchTracker.stop` 三件事（停表 / 覆盖 / 看完上报）一起发起，网络慢不挡本机入账；在途的
    tick 写与播放中发起的上报也一起等。
  - 网页视频页补登记退出 flush（此前开着它直接退出 app，最后一段统计与续播点没人取）。
- **[x] ② 已加自动化测试** — `video_watch_tracker_test.dart`「BUG-2251」组（连看入账、重看不被旧
  记录盖、当场上报、退出等在途写、续播点不倒退）、`exit_flush_test.dart`、
  `remote_client_teardown_test.dart`、`video_study_clock_gate_test.dart` 源码守卫。
- **备注**：`defer` 只留给阅读三域的异常拆栈兜底（正常退出已先写过，那里只在脏时写）。widget
  测试里 dispose 发起的写仍须由用例自己 `flushAll` 后再关库。
