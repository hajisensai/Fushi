## BUG-5692 · torrent-retention-per-tick-full-rederive
- **报告**：2026-12-01（架构审查 downloads-torrent · resume-keepset-hand-union 复审 nit）
- **真实性**：✅ 真问题（效率，不是正确性）。内置引擎每个 resume 保存 tick（`fushi/lib/src/models/app_model.dart:11605` `_saveEmbeddedTorrentResume` → `:11610` `_refreshTorrentRetentionInCallback`）都经 `_loadTorrentRetentionReports` 全量重读旧 JSON 计划（`store.loadAll()`）与下载任务（`loadEmbeddedTorrentResumeIds`）来派生保留集合；只有远程租约已改成变更时推送（`_onPeerTorrentLeasesChanged`）。
- **[ ] ① 未修复** — 方案：第 3 批单次迁移加持久的 `torrent_retention` 登记表（hash → owner），任务行 / 旧计划的创建与删除在同一事务里 retain / release，登记变更推给宿主；届时删掉每个 tick 的全量派生。需要改持久化格式，归第 3 批，不在本批加 schema 台阶。
- **[ ] ② 未加自动化测试** — 计划：迁移后守卫 `_saveEmbeddedTorrentResume` 不再调用 `loadEmbeddedTorrentResumeIds` / `store.loadAll`，并测 retain / release 与任务行增删同事务。
- **备注**：arch/torrent-state 分支（N2 持有登记）留下的余项。
