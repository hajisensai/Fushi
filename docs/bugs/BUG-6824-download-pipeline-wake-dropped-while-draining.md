## BUG-6824 · 下载管线运行期间的唤醒被丢掉，任务要等下一次轮询才开始
- **报告**：2026-12-24（查 `video_download_pipeline_service_test.dart` 一次 30 秒超时时读代码发现）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:3256` 的 `wake()` 在 `_running` 时直接返回，不留记录。两个窗口会丢：①`_drain` 最后一次查库已落空、`_running` 还没清掉；②一轮处理满 8 条（`:3310`）时，第 8 条处理期间的唤醒（可长达一次下载 / 刮削的时长）。丢了都要等 `pollInterval`（默认 5 秒）的下一次轮询。修前行号按 bda9dbd572d。
- **[x] ① 已修复** — 唤醒改经 `packages/fushi_core/lib/src/utils/coalesced_async_runner.dart` 的 `CoalescedAsyncRunner`：运行期间来的唤醒在本轮结束后补一轮，多次合成一轮；一轮抛错不影响补跑。定时轮询只在空闲时起一轮，不为它补轮。`stop()` / `dispose()` 先立停止标志，待补的那一轮与之后的唤醒都不再领取任务。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart`「运行期间到来的唤醒（BUG-6824）」6 条：覆写 `claimNextVideoDownloadJob`，精确卡在「已查完、管线还没拿到结果」时入队；另有处理途中入队、合并、stop、dispose、抛错。修前 5 条红（dispose 那条是防回归）。原语本身在 `packages/fushi_core/test/coalesced_async_runner_test.dart`。
- **备注**：与当初那次 30 秒超时无关：那条用例只唤醒一次，是负载。原先 app 里两份合并实现（`CoalescedAsyncRunner`、`CoalescedRefresh`）收成 fushi_core 的一份；旧 `CoalescedAsyncRunner` 在一轮抛错时会丢掉待补的那一轮，一并修掉。同类：BUG-6826 ～ BUG-6461。每轮 8 条的上限已在 BUG-6464 取消。
