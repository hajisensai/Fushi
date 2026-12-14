## BUG-5702 · video-remote-positions-prefix-scan
- **报告**：2026-12-01（架构重构 H5 复审，PR #4735；审计 video-library-projection 核验风险 3）
- **真实性**：✅ 真问题（性能）。`fushi/lib/src/media/video/remote_video_resume.dart` `watchLocalRemoteVideoPositionsChanged` 订阅整张 `preferences` 表的表级更新，任何偏好写入都会触发一次 `getPrefsByPrefix(videoRemotePositionPrefKeys.positionPrefix)` 前缀全量扫描再比较快照；播放远端视频时每秒一次断点写偏好，就每秒全量扫一次。
- **[ ] ① 未修复** — 根本方案在 H1（偏好核心 / 远端断点落表）：远端断点不再以前缀键存在 prefs 里，而是进带 uid 主键的表、走与书库行同款的逐行变更日志，订阅方按 uid 增量拿变化。依赖 H1（`arch/prefs-core`）与第 3 批的单次持久化迁移（改存储位置），本 PR 不能改持久化。清理条件：删掉 `watchLocalRemoteVideoPositionsChanged` 与库页 `_remotePositionsSub` / `_remotePositionsStale`。
- **[ ] ② 未加自动化测试** — 落地时加「一次无关偏好写入不触发前缀扫描」的计数测试。
- **备注**：H5 复审发现 3②。
