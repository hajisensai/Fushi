## BUG-5731 · app 新任务落点身份按精确后端算、就绪判据按投递规则算：选内置但运行库缺失且配了 qB 时两者不一致
- **报告**：2026-12-01（架构重构 N4 实施中发现，arch/download-runtime-engine）
- **真实性**：✅ 真 bug（代码路径推断，未实测）。就绪判据 `readyVideoDownloadBackend`（规则 `readyTorrentBackend`）
  在「显式选内置引擎、运行库缺失 / 下载服务没备好路径、配了 qB 地址」时答 `qbittorrent`；而新任务的落点身份
  `_currentVideoDownloadBackendIdentity` 按 `config.resolveBackend` 精确解析成 `embedded`、`embeddedAvailable: false`，
  `buildVideoDownloadBackendIdentity` 抛 `VideoDownloadBackendUnavailable`。于是「添加任务」入口按就绪判据放行，
  提交时取落点又失败。N4 第一版还让服务端 `_resolveEngine` 改走就绪规则，把「显式 embedded、库缺失、配了 qB」
  从「不起下载后端」悄悄改成「退到 qB」，两端口径更不一致。
- **[x] ① 已修复** — 根因是「新任务落在哪个后端」没有单一规则。现在引擎里只有一条落点规则
  `resolveTorrentBackendForPlacement`（`packages/fushi_engine/lib/media/torrent/torrent_backend_selection.dart`）：
  **显式选的后端就是它**，不可用就是不可用；只有 `auto` 在内置引擎不可用时退到配好了的 qB（与服务端改动前的
  `_resolveEngine` 语义相同）。app 的落点身份 `_currentVideoDownloadBackendIdentity`、就绪判据
  `readyVideoDownloadBackend`、服务端 `_resolveEngine`（`_identity` 由它的结果派生）都只调它；构造面板 / 旧下载服务
  后端的 `TorrentBackendFactory.forEnqueue` 在显式内置不可用时给 `UnavailableTorrentBackend`（探测如实报不可用），
  不再悄悄改问 qB。能力快照在 app 端也收成一份（`_torrentBackends.availability`）。
  集成方代为拍板（用户可见变化，见 PR #4758 正文）：app 显式内置 + 运行库缺失 + 配了 qB 时，「添加任务」从
  「放行后提交失败」变成「入口直接提示后端不可用」；auto + 运行库缺失 + 配了 qB 时，新任务从「提交失败」变成落到 qB。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/torrent/torrent_backend_selection_test.dart`
  （落点 / 投递 / 工厂三层）、`packages/fushi_server/test/download_host_engine_resolution_test.dart`
  （显式 embedded + 无库 + 配了 qB → 不起下载后端；auto 退 qB）。
- **备注**：拍板台条目待集成方补登（本会话没有拍板台写入凭据），内容见 PR #4758 正文「待拍板」。
