## BUG-6466 · 边下边播请求撞上管线停止时永远不返回
- **报告**：2026-12-25（审查 PR #5796 时提出）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:2604` 的 `importWhileDownloading()` 只在开头看一次 `_disposed`，随后读库；期间管线停下、清空了请求表，之后登记的请求没人会来结算。登记之后才停的，请求会先以「未处理的异步错误」冒出来。行号按 b974bc9ddc8。
- **[x] ① 已修复** — 停止判断与登记放进同一步（`_registerEarlyImportRequest`）：停止要么在登记前（直接报错），要么在登记后（由 `stop()` 报错结算）。登记之后库写不进去的也报错结算。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart`「第 1 / 2 次核对任务时管线停下：请求报错，不永远挂着」。
- **备注**：无。
