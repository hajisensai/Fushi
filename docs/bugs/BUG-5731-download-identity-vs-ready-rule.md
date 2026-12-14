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
  `TorrentBackendFactory.claim`（规则 `classifyTorrentBackendClaim`）：任务落在哪个后端就问哪个，只要配置容得下
  （`auto` 下内置与 qB 都算）、此刻可用且配好了——`auto` 的新任务落点随内置引擎可用性翻转时（app 里下载服务备好
  路径前后；服务端重启前后库从缺到有），已有任务不跟着翻、不被判成后端变了。app 与服务端
  （`ServerDownloadHost._resolveBackend`）都用它；管线连接缓存 `VideoDownloadBackendCache` 改成每种后端各留一个。
  是不是同一台后端靠管线 `_validateBackendBinding` 的身份指纹比对，不靠取后端时拒绝回退；`exact` 只剩「借给已
  配对设备」一处用。没有落点时的报错收成 `throwNoVideoDownloadPlacement`，`buildVideoDownloadBackendIdentity` 去掉了
  `embeddedAvailable` 开关。app 的能力快照与「运行库在不在」也同出一处可覆写的探测
  `probeEmbeddedTorrentCapabilities`。
  第二轮复审补修（同一类：「对已有内容做操作」的入口仍只问当前配置解析出的那一台）：`auto` 的新任务落点翻转后，
  落在另一台上的任务在任务面板里消失；整理文件名的 `_scanTorrents`
  （`packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart`）只列落点那一台的种子，
  qB 上在做种的文件匹配不到任何种子、扫描却判 verified，于是直接在磁盘上改名、做种当场断；改名 / 移动
  （`DownloadRelocateService`）、种子详情、旧下载服务轮询同样只问落点那一台，路径映射也按当前落点的配置档取。
  现在引擎有已有内容视图 `TorrentBackendFactory.routed` → `RoutedTorrentBackend`
  （`packages/fushi_engine/lib/media/torrent/routed_torrent_backend.dart`）：配置容得下、此刻认领得到的每一台都是
  持有者（`classifyTorrentBackendClaim` 逐台判），列表合并、对单个种子的操作分派到它所在的那台，投递 / 探测 / 能力位
  仍问落点那一台（用到时才建）；内置引擎一个种子都没有时不算持有者（`EmbeddedTorrentBackendSource.holdsTorrents`，
  不为列个表建会话，BUG-1053），配置容得下、可能有内容却此刻不可用的列进 `unreachable`。app 的
  `createTorrentBackend`（下载对话框 / 任务面板 / 种子详情 / 下载设置）、旧下载服务与订阅、`downloadRelocateService`、
  `videoFilenameOrganizeService` 都走它；改名 / 移动与整理按**种子所在那台**的配置档取路径映射
  （`AppModel._downloadPathMappingsForBackend`）。整理文件名在有持有者探测失败（qB 连不上时列表按容错契约是空的）
  或有可能有内容的后端够不着时判 unverified，不再把「列不到」当成「没有种子」；原来只看落点那一台的
  `videoFilenameOrganizeShouldConsultBackend` 删除。
  认领分类收进引擎：`TorrentBackendFactory.claim` 返回 sealed `TorrentBackendClaim`
  （`TorrentBackendClaimed` / `TorrentBackendClaimEmbeddedUnavailable` / `TorrentBackendClaimUnconfigured`），用同一份
  能力快照与宿主来源的 `supported` 只算一次；app `_resolveVideoDownloadBackend` 与服务端
  `ServerDownloadHost._resolveBackend` 只把结果映射成 ActionRequired / null（以前两边各手写一遍
  `backendKind == embedded && torrentBackendAdmits(...)`，服务端还把 `embeddedSupported` 写死成 true）。管线连接缓存
  在每次取后端时关掉配置已容不下的那几种（`VideoDownloadBackendCache.retainOnly` + `TorrentBackendFactory.admittedKinds`）。
  用户可见变化见拍板台条目 `review-n4-backend-placement`（集成方登记）：app 显式内置 + 运行库缺失 + 配了 qB 时，
  「添加任务」从「放行后提交失败」变成「入口直接提示后端不可用」，任务面板 / 改名 / 整理不再改问 qB（显式选内置时
  qB 不在配置里）；auto + 运行库缺失 + 配了 qB 时，新任务落到 qB 并能正常下载（以前入口直接拒绝）；auto 下任务面板、
  种子详情、改名 / 移动、整理文件名同时看得到、动得了内置引擎与 qB 上的已有任务；整理文件名在配置容得下的某台后端
  连不上 / 此刻不可用时提示「无法确认是否在做种」（以前当成没有种子直接改磁盘）。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/torrent/torrent_backend_selection_test.dart`
  （落点 / 投递 / 工厂三层，含 `placement` 定成具体后端）、`fushi/test/models/video_download_backend_placement_test.dart`
  （app 层：auto + 内置不可用 + 配了 qB 时就绪判据、`currentVideoDownloadBackendTarget()` 与管线后端解析给出同一个
  qB、binding 非空；运行库缺失时内置任务报运行库不可用；配置换了后端时旧任务取不到后端；显式内置不可用三处一致
  报不可用）、引擎 `classifyTorrentBackendClaim` / `claim`（sealed 三态）/ `routed` 用例（auto 落点翻到内置后 qB 任务仍认领到 qB；
  routed 的持有者 / 够不着分类）、`packages/fushi_engine/test/media/torrent/routed_torrent_backend_test.dart`（列表合并、
  按所在后端分派、落点那一台用到时才建）、`packages/fushi_engine/test/media/video/organize/video_filename_organize_test.dart`
  （种子落在另一台后端时按那台的映射核对、改名分派到那台；够不着 / 探测失败判 unverified）、
  `fushi/test/models/video_download_backend_placement_test.dart` 补管线连接缓存按配置关连接与 app 已有内容视图用例、`packages/fushi_server/test/download_host_engine_resolution_test.dart`
  （显式 embedded + 无库 + 配了 qB → 不起下载后端；auto 退 qB；auto 落点为内置时 qB 任务仍认领到 qB；显式 qB 时
  内置任务认领不到）。
- **备注**：拍板台条目 `review-n4-backend-placement` 由集成方补登（实现会话没有拍板台写入凭据），内容见 PR #4758
  正文「待拍板」。
