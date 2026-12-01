## BUG-5731 · app 新任务落点身份按精确后端算、就绪判据按投递规则算：选内置但运行库缺失且配了 qB 时两者不一致
- **报告**：2026-12-01（架构重构 N4 实施中发现，arch/download-runtime-engine）
- **真实性**：✅ 真 bug（代码路径推断，未实测）。就绪判据 `readyVideoDownloadBackend`
  （fushi/lib/src/models/app_model.dart:10149，规则 `readyTorrentBackend`，
  packages/fushi_engine/lib/media/torrent/torrent_backend_selection.dart）在「显式选内置引擎、
  运行库缺失 / 下载服务没备好路径、配了 qB 地址」时答 `qbittorrent`；而新任务的落点身份
  `_currentVideoDownloadBackendIdentity`（app_model.dart:10101）按 `config.resolveBackend`
  精确解析成 `embedded`、`embeddedAvailable: false`，`buildVideoDownloadBackendIdentity` 抛
  `VideoDownloadBackendUnavailable`。于是「添加任务」入口按就绪判据放行，提交时取落点又失败。
  N4 已把就绪 / 投递 / 认领三条规则收进引擎一处，但「新任务落点身份」该用投递规则还是精确
  规则会改变已有内置任务在运行库缺失时的提示（从「内置引擎不可用」变成「后端实例变了」），
  属用户可见变化，单列。
- **[ ] ① 未修复** — 方案：落点身份改用 `resolveTorrentBackendForEnqueue`（与就绪判据同一条），
  任务认领仍按任务行自己的身份比对；服务端同一规则（`ServerDownloadHost._resolveEngine` 已是）。
- **[ ] ② 未加自动化测试** — 计划：`fushi/test/models/` 下对「显式内置 + 运行库缺失 + 配了 qB」
  断言就绪判据与 `currentVideoDownloadBackendTarget()` 给出同一后端。
- **备注**：
