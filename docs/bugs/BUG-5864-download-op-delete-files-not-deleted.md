## BUG-5864 · download-op-delete-files-not-deleted
- **报告**：2026-12-05（第 5 批 BUG-5854 收口时盘点同类发现，未审）
- **真实性**：✅ 真问题（按代码路径判，未复现到用户可见故障）。`VideoDownloadJobFilesNotDeleted`（`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:490`，695 行抛：任务行已删、部分文件被占用没删掉）经 `VideoDownloadPipelineService.deleteJob`（同文件约 2586 行）与 `fushi/lib/src/sync/app_download_host.dart` `deleteJob`（无管线退路，`deletePersistedVideoDownloadJob`）直接穿到下载操作 `delete`（`packages/fushi_engine/lib/sync/downloads/download_ops.dart` `_DownloadOps.delete`）。下载域唯一映射表 `download_failures.dart` `downloadCtlFailure` 不认它，三个面都按未分类错误回 500，而任务其实已经删了——调用方看到「删除失败」，重试却 404。
- **[ ] ① 未修复** — 根本解待拍板：这是「部分成功」，不是一个错误码能表达的。倾向在门面层（`DownloadOpFacade.delete` 的各实现 / `PipelineHostDownloadJobs`）把它收成 `DownloadDeleteOutcome(deletedFiles: false, message: 列出没删掉的文件)` 回 200，而不是往映射表里加一个码；要改回包语义（CLI / WebUI / 互联客户端可见），所以登记在这里，不在 BUG-5854 里顺手改。
- **[ ] ② 未加自动化测试** — 计划：`packages/fushi_server/test/download_ops_contract_test.dart` 加「删除时文件被占用 → 三面同一个回包（任务已删 + 说明）」用例。
- **备注**：BUG-5854 已经把其余会穿到操作层的下载域异常收进唯一一张表；这一条因为语义不同单独登记。
