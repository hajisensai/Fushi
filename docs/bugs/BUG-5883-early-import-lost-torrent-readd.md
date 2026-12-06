## BUG-5883 · early-import-lost-torrent-readd
- **报告**：2026-12-06（arch 第 7 批 play-while-dl 实现时自查发现，PR #4960）
- **真实性**：✅ 真缺口。边下边播提前入库过的任务（`video_download_jobs.imported_early_at` 非空）文件已改名进受管来源，但「后端种子丢了 → 退回 enqueue 重投」的三条路（内置引擎自动重投 `stage_download.part.dart` 快照缺失分支、用户重试 `VideoDownloadPipelineService.retryJob`、用户继续 `_resumeJob`）都按 `_incomingSavePath`（`stage_enqueue.part.dart` `_incomingSavePath`）把种子投回来源暂存目录、用种子原文件名，和来源里已入库的那份拆开；下完后整理阶段也认领不上。
- **[ ] ① 未修复** — PR #4960 先把这三条路对提前入库过的任务改成明确报需处理（`videoDownloadEarlyImportedTorrentLostError`），不静默重投；用户只能删任务（保留文件）后重下。根本修法：enqueue 对提前入库过的任务以暂停态投递到已记录的来源根（`observedSavePath`），按文件行把每个文件改名回 `currentRelativePath`、触发校验后再恢复，让引擎接着已落位的半截数据续传；需要后端「暂停态加入 + 改名 + 校验」能力矩阵，外接 qB / fushi_host 各自验证。
- **[ ] ② 未加自动化测试** — 现有测试只覆盖「报需处理、重试被拒」（`video_download_pipeline_service_test.dart` 的 importWhileDownloading 组）。
- **备注**：边下边播见拍板台 `design-b3-n1-play-while-dl`。
