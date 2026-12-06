## BUG-5884 · play-while-dl-admit-state
- **报告**：2026-12-06（集成方，第 7 批 PR #4960 合并后核查）
- **真实性**：✅ 真 bug。`imported_early_at` 现在只表示「文件已挪进受管视频来源」（`packages/fushi_engine/lib/media/video/download/video_download_pipeline/library_video_stages.part.dart` `_markPlacedWhileDownloading`，先于入库写），但下载页 `fushi/lib/src/pages/implementations/video_download_jobs_panel.dart` 的 `_importedEarlyWhileDownloading` 把它显示成「已入库，可边下边播」，入口又按 `packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart` 的 `videoDownloadJobCanImportWhileDownloading`（`importedEarlyAt == null`）才给。落位后入库失败（数据库报错 / 落位后入库前进程退出）时：UI 说已入库、库里没有条目、入口被藏，只能等下完由整理补。
- **[x] ① 已修复** — 状态与入口收成单一判据 `videoDownloadJobEarlyImport`（engine），「已入库」以库里是否有该任务的条目（`videoDownloadJobHasLibraryEntries`）为准；已落位未入库显示中性「已放进视频来源」并保留入口，重试走认领分支（同路径复用，幂等）；管线请求校验与面板同用这一处
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart`（落位后入库失败 → 重试 → 条目恰好 2、不重复改名）、`fushi/test/pages/video_download_jobs_panel_test.dart`（已落位未入库的中性文案与入口）
- **备注**：
