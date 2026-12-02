## BUG-5692 · torrent-retention-per-tick-full-rederive
- **报告**：2026-12-01（架构审查 downloads-torrent · resume-keepset-hand-union 复审 nit）
- **真实性**：✅ 真问题（效率，不是正确性）。原证据：内置引擎每个 resume 保存 tick（app 的
  `_saveEmbeddedTorrentResume` → `_refreshTorrentRetentionInCallback`，N4 已随维护时钟收归宿主而删除）
  都经 `_loadTorrentRetentionReports` 全量重读旧 JSON 计划（`store.loadAll()`）与下载任务
  （`loadEmbeddedTorrentResumeIds`）来派生保留集合。N4 第一版把信号换成了整张任务表的 watch，反而放大成
  「下载中每个任务每 5 秒 2～3 次全量重派生」（进度 / 租约写行都会触发）。
- **[x] ① 已修复（downloadJobs 与远程租约两类持有者）** — 变更信号改成「保留集合本身」：
  `watchEmbeddedTorrentResumeIds`（`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:951`）
  观察任务表 + 来源表，按与 `loadEmbeddedTorrentResumeIds` 同一判据（`legacyEmbeddedTorrentResumeIds`）从
  观察交来的行重算，按集合相等去重，集合真变了才发；`DownloadRuntime` 把它接到宿主的
  `downloadJobRetention` 槽（只报这一类持有者），app（`fushi/lib/src/models/app_model.dart:11566`
  `_reportDownloadJobRetention`）与服务端（`ServerDownloadHost._reportTorrentRetention`）直接记进登记，不再
  重读旧计划与租约；租约表交来的全量也直接记（服务端不再回头重读）。
  **余项**：旧 JSON 计划（app 独有）仍在旧下载服务 20 秒一拍的 tick 里 `store.loadAll()` 重报
  （`fushi/lib/src/models/app_model.dart:11546` `_refreshLegacyPlanRetentionTick`，只在内置引擎会话开着时）。
  旧计划没有别的变更信号；彻底去掉要第 3 批单次迁移加持久的 `torrent_retention` 登记表（hash → owner），
  旧计划的创建与删除在同一事务里 retain / release，届时删掉这个 tick。需要改持久化格式，归第 3 批。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/download/embedded_torrent_resume_ids_watch_test.dart`
  （进度写入不发、任务进出保留集合才发、与 `loadEmbeddedTorrentResumeIds` 同一判据）；
  `fushi/test/models/download_start_generation_guard_test.dart` 钉住 app 的 `downloadJobRetention` 是这一代资源发出的回调。
- **备注**：arch/torrent-state 分支（N2 持有登记）留下的余项；N4（arch/download-runtime-engine）修掉主体。
