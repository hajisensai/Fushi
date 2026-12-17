## BUG-6094 · 投递在途时暂停未停后端
- **报告**：2026-12-12（反馈 jjlW4qIJS8，HBK-AUDIT-222）
- **真实性**：✅ 真 bug。修复前 `packages/fushi_engine/lib/media/video/download/video_download_pipeline/stage_enqueue.part.dart:80-109` 等待投递与检查点后才提交后端 ID，`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:2181-2198` 在回执到达前读不到 ID，直接将本地任务标记暂停并撤销租约，后端继续下载。
- **[x] ① 已修复** — 按任务串行投递、暂停、继续与删除。投递完成后用户动作读取最新绑定，反向排队时投递前复核持久租约与状态。后端接受后在检查点之前持久化任务 ID，检查点失败也能暂停并在恢复时继续检查点。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart` 阻塞后端 add 回执，在途发起暂停，放行后检查后端已暂停、任务已移交，恢复复用原任务。另覆盖检查点失败后暂停、恢复和重做检查点。
