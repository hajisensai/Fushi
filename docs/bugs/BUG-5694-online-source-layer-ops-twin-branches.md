## BUG-5694 · online-source-layer-ops-twin-branches
- **报告**：2026-12-01（用户：架构重构 M1 复审 low，PR #4716）
- **真实性**：✅ 真问题（架构债，非崩溃）。M1 的宿主契约 `OnlineSourceHost`（`fushi/lib/src/media/online/host/online_source_host.dart`）只收了**扩展**这一层（仓库 / 目录 / 已装扩展 / 启停 / 卸载 / 安装 / 更新）；**已装源**这一层（源的启停 / 置顶 / 排序 / 清数据 / 筛选浏览）没有进契约。Mihon 的源单位是「扩展里的一个源」（一个扩展多个源），LNReader 一个插件就是一个源，所以源层不能复用扩展层的方法。结果：
  - ops 里源层（`/api/admin/sources` 一组与源设置 / 筛选 / 浏览）仍按 `kind == novel` 分两支：`fushi/lib/src/ops/ctl_online_routes.dart` 的 `listSources`、`setSourceSettings`、`clearSourceData`、`listFilters`、`browseSource`；
  - UI 的置顶 / 重排经 `InstalledSourcesSpec` 回调各自注入（`online_installed_sources_section.dart`），与 ops 不是同一个入口。
- **[ ] ① 未修复** — 根本方案：把「已装源」做成契约的第二层能力（宿主无关的 `InstalledSourceEntry` 视图 + `setSourceEnabled` / `setSourcePinned` / `reorderSources` / `clearSourceData`，按源 key 寻址），UI 的 `InstalledSourcesSpec` 与 ops 都只调契约；ops 的源层双分支随架构重构 ops-reimplements-catalog（操作目录收口）一起删。
- **[ ] ② 未加自动化测试** — 契约落地时在 `online_source_host_guard_test.dart` 加「ops 源层不再按 kind 分支」的守卫。
- **备注**：M1（PR #4716）第 2 轮返修后，扩展层 ops（`/api/admin/extensions` 下全部路由：仓库增删同步、扩展列表、安装、更新、卸载、扩展启停）只经契约：列表由 `installedExtensions` / `extensionCatalog` / `extensionUpdates` 派生，单条安装按契约的 sealed 能力类型（`DirectInstallSourceHost` / `VerifiedInstallSourceHost`）分派，守卫 `online_source_host_guard_test.dart`「ops 扩展层…不按 kind 分支」按路由表派生处理函数逐个查。第 1 轮时这句备注写得比代码超前（`listExtensions` / `installExtension` 当时仍按 kind 分两支），复审指出后已修正。宿主专属的附加字段（Mihon 的 `lib`、仓库 `error`、`lastSyncAt`）按条目 raw / 宿主能力补，不构成分支。本条只剩源层。
