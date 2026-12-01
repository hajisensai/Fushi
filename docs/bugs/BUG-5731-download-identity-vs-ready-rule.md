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
  复审补修（同一类：「本机当前后端」在 app 里仍有两份解析）：落点身份按落点规则、管线认领任务时取后端却按
  `resolveTorrentBackendExact`（连 `auto` 也不回退），而 app 交进去的配置是原样的 `auto`。`auto` + 内置不可用 +
  配了 qB 时就绪判据放行、任务按 qB 身份落库，管线取后端拿到 null、任务刚建就卡在「原后端没配置」。现在引擎的
  `TorrentBackendFactory.placement` 是唯一解析结果：按落点规则定出具体后端、把配置定成这个具体后端（与服务端
  `_qbConfig` 一样，`auto` 不原样流到下游），并按同一份能力快照构造后端；app 的落点身份、就绪判据、旧任务迁移
  的认领都从它派生（`AppModel._videoDownloadPlacement`）。管线认领已有任务改走同形状的
  `TorrentBackendFactory.claim`（规则 `resolveTorrentBackendForClaim`）：任务落在哪个后端就问哪个，只要配置容得下
  （`auto` 下内置与 qB 都算）、此刻可用且配好了——`auto` 的新任务落点随内置引擎可用性翻转时（app 里下载服务备好
  路径前后；服务端重启前后库从缺到有），已有任务不跟着翻、不被判成后端变了。app 与服务端
  （`ServerDownloadHost._resolveBackend`）都用它；管线连接缓存 `VideoDownloadBackendCache` 改成每种后端各留一个。
  是不是同一台后端靠管线 `_validateBackendBinding` 的身份指纹比对，不靠取后端时拒绝回退；`exact` 只剩「借给已
  配对设备」一处用。没有落点时的报错收成 `throwNoVideoDownloadPlacement`，`buildVideoDownloadBackendIdentity` 去掉了
  `embeddedAvailable` 开关。app 的能力快照与「运行库在不在」也同出一处可覆写的探测
  `probeEmbeddedTorrentCapabilities`。
  用户可见变化见拍板台条目 `review-n4-backend-placement`（集成方登记）：app 显式内置 + 运行库缺失 + 配了 qB 时，
  「添加任务」从「放行后提交失败」变成「入口直接提示后端不可用」，任务面板 / 改名 / 整理不再改问 qB；auto + 运行库
  缺失 + 配了 qB 时，新任务落到 qB 并能正常下载（以前入口直接拒绝）。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/torrent/torrent_backend_selection_test.dart`
  （落点 / 投递 / 工厂三层，含 `placement` 定成具体后端）、`fushi/test/models/video_download_backend_placement_test.dart`
  （app 层：auto + 内置不可用 + 配了 qB 时就绪判据、`currentVideoDownloadBackendTarget()` 与管线后端解析给出同一个
  qB、binding 非空；运行库缺失时内置任务报运行库不可用；配置换了后端时旧任务取不到后端；显式内置不可用三处一致
  报不可用）、引擎 `resolveTorrentBackendForClaim` / `claim` 用例（auto 落点翻到内置后 qB 任务仍认领到 qB）、`packages/fushi_server/test/download_host_engine_resolution_test.dart`
  （显式 embedded + 无库 + 配了 qB → 不起下载后端；auto 退 qB；auto 落点为内置时 qB 任务仍认领到 qB；显式 qB 时
  内置任务认领不到）。
- **备注**：拍板台条目 `review-n4-backend-placement` 由集成方补登（实现会话没有拍板台写入凭据），内容见 PR #4758
  正文「待拍板」。
