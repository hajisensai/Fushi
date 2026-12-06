## BUG-5879 · server-srs-proto1-main-tables-hidden
- **报告**：2026-12-06（agent 自查：做拍板 design-srs-proto1-main-db-import 时按类盘点「打开复习库却不带主库守卫」的入口）
- **真实性**：✅ 真缺口（未在真实数据上复现）。无头服务端开复习库 `packages/fushi_server/lib/src/server_srs.dart` `_openStorage` 里的 `SrsStorage.open(directory: dir)` 不传 `legacy`，所以不做 `srsLegacyMainDatabasePending` 判定，也不做协议 1 主库表导入（`srsImportLegacyMainDatabase`）。服务端的 `<support>/fushi.db`（`headless_host.dart` 的 `db`）要是带着协议 1 的 `srs_*` 用户数据（比如把旧版 app 的数据目录直接交给服务端用），第一次开库会在旁边建出空的 `srs4.db`。之后守卫看到目录里有库就判「已搬过」，那份数据就再也进不来了。app 主进程走的是 `SrsStorageHost`，它传 `legacy`，迁移面板「开始升级」时先导入，所以 app 不受影响。
- **[ ] ① 未修复** — 建议的根本解：`ServerSrs` 收主库连接，`_openStorage` 在 `gen4_migrate_status` 之前先跑导入（服务端本来就无头自动迁移，导入与它同一种自动语义），导入失败记成 `ServerSrsGenState.error`、不开库；`SrsStorage.open` 同时带上 `legacy` 当守卫。导入要经 `SrsGen4MigrationBackend` 走（接口加 `importProtocol1`），服务端测试才能换成假的。
- **[ ] ② 未加自动化测试** — 应补：`server_srs` 测试里放一份带协议 1 用户数据的主库，断言先导入、再迁移、最后开库，并且不会先建出空库。
- **备注**：服务端 11-05 才有，早于协议 1 时代的服务端主库不存在，只有拿旧 app 数据目录给服务端用才会触发。影响面小，所以登记下来，没有并进这次的 PR #4946。
