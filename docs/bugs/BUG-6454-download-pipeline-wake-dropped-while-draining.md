## BUG-6454 · 下载管线收尾瞬间入队的任务要等下一次轮询才开始
- **报告**：2026-12-24（查 `video_download_pipeline_service_test.dart` 一次 30 秒超时时读代码发现）
- **真实性**：⚠️ 按代码推断，未写用例复现。`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:3255` 的 `wake()` 在 `_running` 时直接返回；上一轮 `_drain` 已查到没有任务、`_running` 还没清掉的间隙里入队的任务，这次唤醒就丢了，要等 `pollInterval`（默认 5 秒）的下一次轮询才开始。
- **[ ] ① 未修复** — 应记下「运行期间又被唤醒」，一轮结束后再跑一轮。
- **[ ] ② 未加自动化测试** —
- **备注**：与那次超时无关。那条用例只在入队时唤醒一次，没有先在跑的一轮；日志里超时后用例继续执行到第 121 行（等待条件已经成立），同文件其余用例也慢了 5 到 25 倍，是负载。
