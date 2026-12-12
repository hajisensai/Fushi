## BUG-5743 · 服务端借给已配对设备的引擎按启动时落点取后端：auto 落点在重启间翻转后，旧租约所在后端上的远程任务够不着
- **报告**：2026-12-02（PR #4758 第三轮复审按类盘点时发现，arch/download-runtime-engine）
- **真实性**：✅ 真 bug（代码路径推断，未实测）。`ServerDownloadHost.withPeerBackend`
  （`packages/fushi_server/lib/src/download_host.dart:212`）按启动时定下的 `_resolvedBackend`
  （`download_host.dart:419`，`_resolveEngine` = 新任务落点规则）取后端，远程引擎路由的全部操作（列表、暂停、删除、
  详情）都只问这一台。`torrent.engine: auto` 时落点随内置库可用性在重启之间翻转：库缺失时起的服务端把已配对设备
  投来的远程任务落在外接 qB 上；之后装上库重启，落点变成内置引擎，租约（`PeerTorrentLeaseStore`，只记 hash、不记
  后端）里那些任务仍在 qB 上做种 / 下载，对端却再也列不到、停不了、删不掉。与 BUG-5731 第二轮复审修掉的那一类
  （app「对已有内容做操作」只问落点那一台，已改走 `TorrentBackendFactory.routed`）同源，但服务端的远程引擎路由
  没有接上那个视图。app 借出的是 `exact`（`auto` 下只借内置引擎、不借 qB），不受影响。
- **[ ] ① 未修复** — 根本方案：远程引擎路由改走 `TorrentBackendFactory.routed` 那一类「配置容得下的全部后端」视图，
  投递落在落点那一台，对单颗种子的操作分派到它所在的那台。服务端的外接 qB 是常驻共享客户端（管线与路由共用、
  不随单次操作关），而 `RoutedTorrentBackend` 收尾时会关掉成员连接，接入前要先把「成员连接归谁关」收进视图
  （成员可声明为借用），不能每次操作新建 qB 客户端（每次都要重新登录）。本轮 PR 已经很大，留作单独一次改动。
- **[ ] ② 未加自动化测试** — 修复时在 `packages/fushi_server/test/` 加用例：`auto` + 租约任务在 qB 上 + 落点为内置时，
  `withPeerBackend` 的列表含该任务、暂停分派到 qB。
- **备注**：不改持久化格式（租约文件不需要记后端：所在后端由视图向各台按 hash 问出来）。
