# 第 3 批落地设计：改持久化模型，合成一级迁移（v182 → v183）

总方案见 `docs/specs/2026-11-28-architecture-redesign.md`（分支 `claude/fushi-architecture-redesign-0315a3`）§2、§3 第 3 批、§4「只迁移一次」；审计原文在同分支 `docs/reviews/2026-11-28-architecture-audit/<域>.md`，下文用 `域/发现 id` 引用，方案以各条「修正后的方案」为准。现状以 `origin/develop` `e095f6213b` 为准。

本文是设计，不是已完成的工作。需要用户取舍的点集中在 §10，每条带推荐；拍板之前不影响 PR-0 与不涉及这些点的 PR 开工。

## 0. 范围与结论

| 项 | 持久化变化 | 迁移段 | 宿主文件步骤 |
|---|---|---|---|
| D2 逻辑路径 `StoredPath` | 约 40 个路径列、8 个路径类偏好键、`profile_settings` 同名键、`media_open_history.snapshot_json` 的值改成 `StoredPath` 文本形态；列名不变 | `d2/*` | 固定目录收拢（`local_audio_*.db`、`window_icon_*.png`）、服务端词典目录与 app 统一 |
| D3 受管文件账本 | 新表 `managed_files`、`managed_file_refs` + 属主删除触发器 | `d3/backfill` | 无（首轮对账是后台工作，不是迁移） |
| E3 来源成员表 | 新表 `source_entries`；`media_sources` 加 `last_scan_id` | `e3/backfill` | 无 |
| E5 增强作业表 | 新表 `library_enrichment_jobs` | `e5/seed` | 无 |
| F5 状态搬出偏好表 | 第一步不改数据（按键类别决定是否抬 `prefs_version`）；第二步由 H1 / I1 / I2 / E3 各自搬走自己的键族 | 各项段内 | 无 |
| H1 `VideoProgressStore` | 新表 `video_progress`；`video_books` 删 `last_position_ms` / `last_played_at` / `completed_at` | `h1/progress` | 无 |
| I1 有声书单一身份 | 新表 `audiobook_identities`；`audiobooks`、`srt_books` 加 `audiobook_id`；`srt_books` 加两列吸收 `srt_book_*` 状态键 | `i1/identity` | 无 |
| I2 播放状态 | 新表 `audiobook_progress`、`audiobook_playback_settings`；`audiobooks` 删 `follow_audio` | `i2/state` | 无 |
| L1 漫画进度单表 | 不加表；本地卷进度搬进 `manga_chapter_states`，`reader_positions` 里的漫画行删除 | `l1/manga` | 无 |
| M2 源偏好 / LNReader 入库 | 源偏好不改 schema；LNReader 新表 `lnreader_stores`、`lnreader_plugins`、`lnreader_plugin_storage` | 无（DDL 在 `s01`） | `m2/lnreader_import` |
| N1 删旧 JSON 计划系统 | 不改 schema | 无 | `n1/legacy_plans_final` |
| B5 host 身份 | 不改 schema，不做批量迁移；连上 host 拿到真实 hostId 时运行期单事务补行（落地为启动归并 + 写口归并，见 §3.12 末「落地偏离」） | 无 | 无 |

结论先行：

1. **只有一级台阶 v183**，内部按「段」组织，段是事务与重入的单位，完成情况记在新表 `schema_migration_segments`。drift 2.33 不给迁移包事务、`user_version` 在整个 `beforeOpen` 成功后才写（`drift-2.33.0/lib/src/runtime/executor/helpers/engines.dart:528-563`），所以「中途崩溃可重入」必须靠段账本，不能靠一个大事务。
2. **跳数只有 182 → 183**：上一个正式版 v3.4.2 的 schema 就是 182（`git show v3.4.2:packages/fushi_core/lib/src/database/db_schema_version.dart`），`develop` 也是 182（`db_schema_version.dart:8`）。
3. **所有改 schema 的定义一次进 PR-0（schema 冻结）**，各项 PR 只填自己的段实现、不再碰 `tables.dart`（D2、H1、I2 三个改列类型 / 删列的除外，见 §8）。这样十几个 PR 可以同时开工。
4. **整批在集成分支 `integration/batch3` 上收齐，验完一次合进 `develop`**：`develop` 每次 push 都自动传 TestFlight（CLAUDE.md「TestFlight 不用人管」），半套迁移进 `develop` 就会让测试用户的库停在中间形态，而「只迁移一次」不为中间形态写迁移。
5. **互联 wire 不改**：进度类端点传的是类型化字段（`positionMs` / `positionUpdatedAtMs` 等），不传偏好键名（`local_library_host_service/audiobooks.part.dart` `listAudiobooks`；`fushi_library_host_service.dart:3100-3125` `RemoteVideoInfo`）。所以总方案 H1 的「旧偏好键在兼容窗口内单点双写」不需要做，理由见 §3.6。
6. **备份**：app 备份加显式 `formatVersion`（旧包无此字段 = 1），新版读旧包靠同一个 v183 迁移内核在包内库上跑一遍；旧版读新包已经会被 schema 门拒绝（`sync_settings_schema/backup.part.dart:1091`、`ops/ctl_data_routes.dart:245,419`，再加开库降级保护 `database.dart:1636-1652`），不会静默悬空。

## 1. 现状核对（对总方案与审计的修正）

| 事实 | 证据 | 对设计的影响 |
|---|---|---|
| 迁移不在事务里，`user_version` 在 `beforeOpen` 全部成功后才前移 | drift `engines.dart:528-563`；`database.dart:1634` `onUpgrade` 是裸闭包，靠 339 处 `_tableExists` / `_columnExists` 求幂等 | v183 用段账本 + 每段一个事务；不再写存在性守卫 |
| `onUpgrade` 里可以开事务 | 先例 `database.dart:2336` `await transaction(...)` | 每段一个 `transaction` |
| 主库连接在后台 isolate，但迁移回调的 Dart 代码在调用方 isolate 跑 | `database.dart:427` `NativeDatabase.createInBackground` | 列改写尽量写成 SQL 集合操作，只有 JSON 形态在 Dart 里逐行做（§2.6） |
| 开库方有 app 主进程、`:popup`、SRS 写入宿主、备份恢复 / 合并的包内库、数据根迁移、服务端，共约 30 处 `FushiDatabase(...)` | `app_model.dart:2301,6207,7123`；`sync/backup_service/restore.part.dart` 多处；`server_runtime.dart:221` | 迁移需要的「根」与「偏好登记表」做成构造期必填参数（§2.3），漏传编译不过 |
| `:popup` 也会先于主进程开库（PROCESS_TEXT 唤起） | `app_model.dart:7110-7125`，开库前已 `_prepareRuntimeDirectories()` | `:popup` 同样能给出根，可以跑迁移 |
| D1 `StorageArea` 已落地，根是封闭枚举 | `fushi_engine/lib/foundation/storage_area.dart:37-75` `StorageRootId`；`:197` `StorageArea`；app `AppStorageArea`、服务端 `ServerStorageArea` | D2 的 rootId 直接用 `StorageRootId.name`，补两个根（§3.1） |
| F1 `PrefKey` 登记表已落地，键带 `PrefKind.setting/state` | `fushi_core/lib/src/prefs/pref_key.dart:19,48,354` | F5 第一步直接读它 |
| F5 第一步还没做：每次写偏好都抬 `prefs_version` | `database_prefs_media.part.dart:152,192,227,262,281,331` | 纳入本批（不改 schema，但与第二步同批交付） |
| F2 `PrefsCore`、E1 扫描器进引擎、E2 `SourceKindSpec` 都还没落地 | 全仓无 `class PrefsCore` / `SourceKindSpec` | F5 第一步不依赖 F2，在库写入口做；E3 要同时改 app 与服务端两个扫描器（§3.3） |
| 路径清单的声明表在 app 层，服务端用不到 | `fushi/lib/src/storage/path_rebase_coverage.dart`：169 列声明，其中 documentsRooted 29 列、externalUserPath 11 列；偏好 supportRooted 3、documentsRooted 5 | 清单下沉到 `fushi_core`，按 `TableInfo` 键控，成为 v183 改写与运行期类型的唯一来源 |
| `video_books` 已有 `last_played_at`（位置的时刻戳） | `tables.dart` `VideoBooks.lastPlayedAt`（v85） | 审计修正版说的「加 `position_updated_at`」其实已有；H1 改为整体搬进 `video_progress` |
| 远端视频进度键是随 Profile、可同步的 | `app_pref_keys.dart:649-774` 全部 `PrefPolicy.profile`（`profileScoped: true, syncable: true`，`pref_key.dart:98-102`）；注释写明「按现状的默认策略登记」 | 搬表即取消按 Profile 区分，用户可见，§10 Q2 |
| 有声书的跟随 / 调轴 / 倍速 / 音量是设置类，位置是进度类 | `app_pref_keys.dart:455-485,571,576` | I2 拆两张表，分别跟备份的「进度」「设置」类别 |
| 旧 JSON 下载计划导入器已经把 Jimaku 意图与非视频内容种类映射进管线表 | `video_download_legacy_importer.dart:293-397,428` | N1 不需要加列 |
| 备份包已有 `schemaVersion`，没有格式版本 | `backup_service.dart:210-346` `BackupMeta` | 加 `formatVersion` |
| 服务端备份已有 `formatVersion = 2` | `fushi_server/lib/src/backup/server_backup.dart:50` | 升到 3 |
| 没有「升级库与新装库结构等价」的守卫，也没有任何真实 fixture 库 | `fushi/test/database/`、`packages/fushi_core/test/` 下无 `.db` / `.sql` fixture | PR-T 新建 v182 发版 fixture 与结构等价守卫 |

## 2. 迁移框架（各项共用）

### 2.1 版本

- `kFushiDbSchemaVersion` 182 → 183，只改一次。
- 若第 3 批合入前又发了一个改 schema 的热修正式版（183），本批改成 184，`from < 184` 一个分支；段账本的段 id 与版本号无关，不用改任何段代码。
- 低于 182 的库照旧走现有阶梯到 182 再进本台阶；本台阶只假设「输入是 182 的形状」，不为 182 以前的任何形态写特例（§4「只迁移一次」）。

### 2.2 段账本

新表（PR-0）：

| 表 `schema_migration_segments` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `segment_id` | TEXT | PK | 如 `d2/video_books`、`h1/progress`、`m2/lnreader_import` |
| `schema_version` | INTEGER | NOT NULL | 本批恒 183 |
| `kind` | TEXT | NOT NULL | `db`（台阶内的库段）/ `host`（开库后的宿主文件步骤） |
| `completed_at` | INTEGER | NOT NULL | 毫秒 |
| `detail_json` | TEXT | NULL | 计数等诊断（改写了多少行、多少值落到 `fushi-ext:`），只写不读 |

规则：

- 每个库段 = 一个 `transaction`，**第一条语句就是 `INSERT OR IGNORE INTO schema_migration_segments(...)` 本段的账本行**：影响 1 行 = 本进程拿到写锁、本段未做过，接着在同一事务里做数据改动，提交时账本行与数据一起落盘；影响 0 行 = 已有已提交的账本行（只可能是做完了的），整段跳过。崩溃回滚时账本行随事务一起消失。这样「查是否做过」与「拿写锁」是同一条写语句，避免 deferred 事务「先读后写」在两个进程同时升级时的锁升级冲突。
- 段内语句写成幂等形态（`INSERT OR IGNORE`、按 `fushi-` 前缀识别已改写值），这是第二道保险，不是靠它兜底。
- 新装库（`onCreate`）在 `createAll` 后把全部 v183 段一次性记为完成：新库没有存量可搬。
- 段登记顺序写在一个列表里（`migrations/v183/segments.dart`），PR-0 就把所有段 id 按最终顺序登记好，实现位先放 `PendingSegment`。**存在 `PendingSegment` 时升级直接抛 `Batch3IncompleteError`**（库原样不动，`user_version` 不前移），新装库不受影响。这样集成分支在任何时刻都能用新装库开发，但不可能把真实旧库迁成半套。

### 2.3 开库上下文 `DatabaseHostContext`

`FushiDatabase` 的每个构造器都必须给（PR-0，`fushi_core/lib/src/database/database_host_context.dart`）：

```dart
final class DatabaseHostContext {
  final StorageRootTable roots;          // 本次迁移用来判「绝对路径属于哪个根」的根表
  final PrefKeyRegistry prefRegistry;    // F5：键类别；D2：路径类键的值形态
  final LegacyRootHints legacyHints;     // iOS 容器 / Android 包路径别名、沙盒重定位台账里的旧根
  final MigrationFaultInjector? faults;  // 仅测试
}
```

| 开库方 | 上下文来源 |
|---|---|
| app 主进程 / `:popup` / SRS 写入宿主 | `AppPaths` 解析后的根 + app 登记表 |
| 服务端 | `ServerPaths` 注册的根 + 服务端登记表 |
| 备份恢复 / 合并时打开包内库 | `DatabaseHostContext.forBackupBlob(BackupMeta)`：用包里记录的**源设备**根（§4.2） |
| 数据根迁移、测试 | 显式构造 |

只在 v183 段与 F5 写入口用到它；运行期解析 `StoredPath` 走引擎的根注册表（§3.1），不经它。

### 2.4 迁移前快照

- 2026-12-09 起（拍板 `pr4463-chain`）与「更新前还原点」合成一套：每次升级（不只 v183）都在升级锁内、`onUpgrade` 开头拍一份 `restore_points/<id>/fushi.db`（`restore_points.dart` 的 `takePreUpgradeRestorePoint`），写不下按写失败自身的错误分类抛类型化异常、拒绝升级并提示，不跳过快照（§10 Q7）。
- 上次升级中途崩溃：`upgrade_pending.fushi.json` 指着那次拍的还原点，重试沿用、不对升到一半的库重拍。旧版写下的 `fushi.db.pre-v183` 开库前收编成还原点。
- 保留按还原点的保留策略（每库最新 3 份更新前还原点），设计见 `docs/specs/2026-11-25-auto-backup-restore-points.md`。

### 2.5 段顺序与事务边界

库段（`onUpgrade` 内，`from < 183`，按序执行）：

| 序 | 段 id | 内容 | 依赖 | 事务 |
|---|---|---|---|---|
| 0 | `s00/ledger` | 建 `schema_migration_segments`（`CREATE TABLE IF NOT EXISTS`） | 无 | 独立事务 |
| 1 | `s01/ddl` | 本批全部新表、新列、新索引、触发器（§3 各节表结构）。SQLite 的 DDL 是事务性的，一个事务建完 | s00 | 一个事务 |
| 2 | `i1/identity` | 回填 `audiobook_identities` 与两张表的 `audiobook_id`；`srt_book_*` 状态键进 `srt_books` | s01 | 一个事务 |
| 3 | `d2/<表>` × N、`d2/preferences`、`d2/profile_settings` | 路径值改写，每张表一段 | s01 | 每段一个事务 |
| 4 | `i2/state` | 有声书偏好键 → 两张表；删 `audiobooks.follow_audio`（死数据，不回填） | s01（不读 `follow_audio` 列，也不依赖身份键，见 §3.8） | 一个事务 |
| 5 | `h1/progress` | 视频进度键与 `video_books` 三列 → `video_progress`；删三列 | s01 | 一个事务 |
| 6 | `l1/manga` | 本地卷进度 → `manga_chapter_states`；删 `reader_positions` 里的漫画行 | s01 | 一个事务 |
| 7 | `e3/backfill` | 扫描索引键 + 日志键 + 视频 / 音乐 / 游戏的来源归属 → `source_entries` | d2（视频路径已是 `fushi-src://`） | 每个来源一个事务（段 id `e3/source/<id>`） |
| 8 | `d3/backfill` | 受管路径 → `managed_files` / `managed_file_refs` | d2、i1 | 每张属主表一段 |
| 9 | `e5/seed` | 给缺封面的本地视频入列封面作业 | d2 | 一个事务 |
| 10 | `z99/verify` | `PRAGMA foreign_key_check`；断言已退役的偏好键族在 `preferences` / `profile_settings` 里零行；任何一条不成立就抛，`user_version` 不前移 | 全部 | 只读 |

宿主文件步骤（开库成功后、任何媒体服务启动前，由启动任务表执行；app 与服务端共用 `fushi_engine/lib/foundation/host_steps.dart` 的同一个执行器，账本同表 `kind = host`）：

| 序 | 步骤 id | 宿主 | 内容 |
|---|---|---|---|
| H1 | `d2/layout_app` | app | `<support>/local_audio_<时间戳>.db` → `<support>/local_audio/`；`window_icon_<预设>.png` → 固定目录；同事务改对应 `StoredPath` 值 |
| H2 | `d2/layout_server` | 服务端 | `<data_dir>/support/dictionaries` → 与 app 同布局（§10 Q9） |
| H3 | `m2/lnreader_import` | app | `<数据根>/lnreader/state.json` 与 `storage/*.json` → 三张新表 |
| H4 | `n1/legacy_plans_final` | app | 旧版留下的 JSON 计划最后导入一次 |

文件步骤的崩溃纪律统一：先复制成目标旁的暂存件 → 全部成功后在**一个库事务**里改值并写账本 → 再提交暂存件、删源。中途崩溃时源还在、账本没写，下次启动整步重做（复制是覆盖暂存件，幂等）。这沿用了 `android_stray_library_merge.dart` 文件头写明的顺序。

执行器的失败契约（M2b #4749 落地时定下，已在 P0 #4752 定稿并入 `host_steps.dart` / `server_host_steps.dart`，M2b 不再改这两个文件）：

- **失败策略由步骤声明**：`FileHostStep.failurePolicy`，默认 `HostStepFailurePolicy.abortStartup`——失败原样抛出 `run()`、宿主中止启动、下次启动整步重做（H1 / H2 / H4 都是这一档）。只有真有消费端在原地重试的步骤才声明 `retryByConsumer`，本批只有 H3 `m2/lnreader_import`。
- `run()` 只接 `on Exception`，且只对 `retryByConsumer` 的步骤把失败隔离进 `HostStepReport.failed`（`HostStepFailure`：步骤、原始错误、栈），其余步骤照跑。`Error`（编程错误：apply before prepare、`TypeError`、模拟崩溃）不论策略一律原样上抛，不放宽成 `on Object`。因此步骤读不可信输入时**不得**用类型断言把坏数据变成 `Error`（见 §3.10 导入）。
- 单步入口 `runStep(V183HostStepId)`：消费端的重试入口，失败原样抛；已完成的只补 `finish`；`Pending` 步骤抛 `StateError`，不属于本宿主的抛 `ArgumentError`；同一步骤的并发调用（启动表 + 消费端重试）合并成一次。
- 服务端 `runServerHostSteps` 没有按步骤重试的消费端：`report.failed` 有条目就把第一条原样抛出，不在服务端被悄悄隔离。

### 2.6 性能

- 列改写用集合 SQL：对每个根（按根路径长度降序）一条 `UPDATE t SET c = 'fushi-root://<id>/' || replace(substr(c, <len+2>), '\', '/') WHERE c LIKE '<根>/%' ESCAPE ...`（Windows 上按大小写不敏感比较），最后一条把剩余的非空、非 URL、非 `fushi-` 值包成 `fushi-ext:`。
- JSON 形态（`playlist_json`、字幕四态、字体 catalog、`local_audio_dbs` 等 10 种 `PathValueShape`）在 Dart 里按 500 行一批读改写。
- D3 回填不 stat 文件（`bytes` 置 NULL，由后台对账补），E3 回填不碰磁盘。
- 首启升级期间 app 停在启动遮罩，显示「正在升级数据」，进度来自段计数。

## 3. 逐项设计

### 3.1 D2 逻辑路径 `StoredPath`

审计：media-storage/absolute-path-persistence、backup-restore-rebase-fork、server-no-path-relocation、picked-video-copies-support-root（均按修正版）。

**值类型**（`fushi_core/lib/src/storage/stored_path.dart`，纯 Dart，PR-0 落地）：

```dart
sealed class StoredPath {
  const factory StoredPath.inRoot(StorageRootId root, String rel) = RootedPath;   // fushi-root://<root>/<rel>
  const factory StoredPath.inSource(int sourceId, String rel) = SourcePath;       // fushi-src://<media_sources.id>/<rel>
  const factory StoredPath.external(String absolute) = ExternalPath;              // fushi-ext:<绝对路径原样>
  const factory StoredPath.uri(String uri) = UriPath;                             // content:// http(s):// 等原样
  static StoredPath parse(String stored);   // 不认识的形态抛，不猜
  String encode();
}
```

- 文本形态：`fushi-root://`、`fushi-src://`、`fushi-ext:` 三个固定前缀；rootId 取 `StorageRootId.name`（全部 ≥ 2 字符，白名单校验），不可能与盘符 `C:\` 撞形。`rel` 用 `/` 分隔、不含 `..`、不以 `/` 开头，不做 URI 编码（按前缀切，不走 `Uri.parse`）。
- `^[a-z][a-z0-9+.-]*://` 且不是 `fushi-` 前缀的原样当 `UriPath`（`content://`、`http(s)://`、`smb://` 等）。
- 列的 Dart 类型改成 `text().map(const StoredPathConverter())()`，仓库写入只能传 `StoredPath`，绝对路径字符串在类型上写不进去。

**根**：沿用 `StorageRootId`（`storage_area.dart:37-75`），补两个：

| 新根 | 解析 | 用途 |
|---|---|---|
| `downloads` | 偏好 `download_save_root` 的值（它自己存成 `StoredPath`） | 换下载根 = 搬文件，库不动；`download_root_migrator.dart:193` 的全库改写删除 |
| `androidAltDocuments` | Android 上未被选为锚点的那个书库候选根（`AppPaths.androidStrayLibraryRoot`） | 迁移时落在落选根里的散书得到可表达的形态；散书合并改为「搬文件 + 只把这批行的根从 `androidAltDocuments` 改成 `documents`」（修正版 (b)） |

`media_sources` 行就是用户命名的外部库根（修正版「libraryScanRoot」）：来源里的文件存 `fushi-src://<id>/<rel>`，服务端换挂载点 / 用户换来源根只改 `media_sources.root_path`。`root_path` 本身仍存绝对路径（它是根的定义，不是引用）。

**运行期解析**：`RootRegistry`（**落地偏离**，D2-core #4799：放在 `fushi_core/lib/src/storage/root_registry.dart`，不在 `fushi_engine/lib/foundation/engine_paths.dart` 旁——读写路径列的不只是引擎，`fushi_audio` 等只依赖 `fushi_core` 的包也要在仓库边界换算，且 v183 迁移与 `PrefsCore` 的读出换算都在 core；它是纯 Dart 的字符串换算，放 core 不碰平台）。形态是**每个 isolate 一份的全局实例** `rootRegistry`：宿主在根解析完成后、开库前 `registerRoots(StorageRootTable)`（app：`AppPaths.resolve` 后；服务端：`ServerPaths`），开库后 `bindDatabaseDefinedRoots(db)` 登记库里定义的根（本地来源根、下载根偏好）并随 `media_sources` / 偏好变化更新，订阅随这一代连接关闭取消；数据根迁移后重新 `registerRoots`。没登记就解析是编程错误，抛 `StateError`。测试隔离：用例 `setUp` 里 `registerRoots(...)`、`tearDown` 里 `rootRegistry.reset()`（`@visibleForTesting`）。`rootRegistry.resolve(StoredPath) → String`（解析不了抛 `UnresolvableStoredPathException`）/ `tryResolve → String?` 是唯一把它变成文件路径的地方，没有「解析不了就返回逻辑路径文本」的回退：读者拿 `tryResolve` 的 null 走「文件不在」分支，出 wire 时解析不了就不发该字段（或按协议发 null）。写入方向 `toStored(String) → StoredPath`；编码 / JSON 列与路径类偏好值的写入遇到解不开的值抛 `UnstorablePathValueException`，读出方向遇到解不开的值原值交回并计数（`PathValueReadDiagnostics`）。v183 与运行期判根共用 `StoredPathMapper` 一份实现。下游 D2-server / D2-app 到 `fushi_core` 找注册口。

**清单**：`path_rebase_coverage.dart` 的 169 列声明下沉为 `fushi_core/lib/src/database/stored_path_inventory.dart`，按 `TableInfo` + `GeneratedColumn` 键控（不再用字符串表名），每项给出：`shape`（裸路径 / 10 种 JSON 形态之一）、`ledger`（D3 是否记账、`owner_kind`、`is_dir`）。守卫改为结构断言：遍历 `allTables` 的每个 `TextColumn`，必须在清单里（是路径列或显式 `notAPath`），不再扫源码。路径类偏好键的值形态写在 `PrefKey` 声明上（新字段 `pathShape`），v183 从 `DatabaseHostContext.prefRegistry` 读。

**v183 改写规则（`d2/*` 段）**，对每个非空值：

1. 已是 `fushi-` 前缀 → 跳过（重入）。
2. 匹配 URI 形态 → `UriPath` 原样。
3. 规范化（`p.normalize`；iOS 去 `/private` 前缀；Windows 大小写不敏感）后按最长前缀匹配根表：`documents`、`support`、`platformSupport`、`appCache`、`temp`、`scratch`、`userExports`、`downloads`、`androidAltDocuments`、服务端 `hostData`，以及本地传输的 `media_sources.root_path`（来源根比受管根长时来源根优先，即最长前缀）。
4. 没匹配上时按 `legacyHints` 认旧容器：iOS `/(private/)?var/mobile/Containers/Data/Application/<UUID>/(Documents|Library/Application Support|Library/Caches|tmp)/` 不论 UUID 映射到对应根（**升级本身就会换 UUID**，这一步省不得）；Android `/data/user/0/<pkg>/` 与 `/data/data/<pkg>/` 互为别名；沙盒重定位台账里记过的旧根。
5. 仍不匹配 → `fushi-ext:<原值>`。**这一步无损**：外部路径原样保留，同一台设备上照常能打开，最坏只是「换根后不能自动跟随」，与现状相同。

覆盖面：清单里 documentsRooted 29 列、supportRooted / documentsRooted 偏好 8 个、externalUserPath 中真正是文件引用的列（`media_sources` 除外；`galgames.launch_args` 不是路径，保持纯文本）、`music_tracks.path`、`profile_settings` 里的同名键、`media_open_history.snapshot_json`。字幕四态编码只改「本地文件」那一态，`embedded:<n>`、`off:` 原样。

**删除**（PR-D2-app / PR-D2-backup）：`data_root_migrator.dart` 的 21 个 `_rebase*` 与 `rebaseOpenDatabasePaths`（数据根迁移只搬文件）、`sandbox_relocation.dart` 的库改写、`download_root_migrator.dart` 与 `android_stray_library_merge.dart` 里的全库改写、`backup_service/path_rebase.part.dart` 全文（479 行）、`video_resource_check.dart:55-73` 的读时倒推 `relocateMissingAppDocumentPath`、`library_content_audit.dart` / `android_library_db_witness.dart` 里「从右往左找白名单段」的倒推（改读 `StoredPath` 的根与 rel）、`path_rebase_coverage.dart` 与它的文本守卫。

**wire**：互联、ctl / CLI 输出里带路径的字段（如 `RemoteVideoInfo.coverPath`、副字幕四态值）在边界上 `resolve` 成绝对路径再发，形态与现在相同；对端发来的路径值在边界上按本机根转回 `StoredPath`（落不到本机根的进 `fushi-ext:`，与现在「对端路径在本机解析不到就自然跳过」一致）。

**服务端**：`ServerPaths` 注册根；服务端库在首次以新版启动时由同一个 v183 跑一遍（根取当前 `data_dir`）；`server_backup.dart:343-346` 恢复到另一个 `data_dir` 后不再需要任何路径处理。

### 3.2 D3 受管文件账本

审计：media-storage/ownership-by-prefix-and-fullscan-gc（修正版：两张表、引用计数、单一回收器、保留低频对账）。

| 表 `managed_files` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `root_id` | TEXT | NOT NULL | `StorageRootId.name` |
| `rel_path` | TEXT | NOT NULL | 与 `StoredPath` 的 rel 同口径 |
| `area_id` | TEXT | NOT NULL | `StorageArea.id`（最长 `relativePath` 前缀命中） |
| `is_dir` | BOOLEAN | NOT NULL DEFAULT 0 | 书的解压目录、有声书音频目录按目录记一条 |
| `bytes` | INTEGER | NULL | NULL = 未测；由对账补，不在迁移里 stat |
| `state` | TEXT | NOT NULL DEFAULT `live` | `live` / `pending_delete` / `missing` |
| `state_since` | INTEGER | NOT NULL | |
| `attempts` | INTEGER | NOT NULL DEFAULT 0 | 回收失败次数（只记账，不原地重试） |
| `last_error` | TEXT | NULL | |
| `created_at` | INTEGER | NOT NULL | |
| `last_verified_at` | INTEGER | NULL | |
| 主键 | | `(root_id, rel_path)` | 索引 `(state)`、`(area_id)` |

| 表 `managed_file_refs` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `root_id`, `rel_path` | TEXT | NOT NULL，FK → `managed_files` ON DELETE CASCADE | |
| `owner_kind` | TEXT | NOT NULL | 封闭集合：`epub_book`、`video_book`、`srt_book`、`audiobook`、`galgame`、`media_collection`、`media_image`、`item_image`、`collection_relation`、`video_metadata_extra`、`collection_scrape_meta`、`video_download_job` |
| `owner_id` | TEXT | NOT NULL | 属主主键的文本形态 |
| `created_at` | INTEGER | NOT NULL | |
| 主键 | | `(root_id, rel_path, owner_kind, owner_id)` | 索引 `(owner_kind, owner_id)` |

触发器（`s01/ddl` 建，由清单生成，不手写）：

- 每张属主表一个 `AFTER DELETE`：删掉 `owner_kind = <该表> AND owner_id = OLD.<主键>` 的引用。属主删除走哪条代码路径都不会漏。
- `managed_file_refs` 的 `AFTER DELETE`：该文件已无引用时把 `managed_files.state` 置 `pending_delete`。

写入：路径列的新值只能经 `ManagedStore.adopt(...)` 拿到（同事务登记文件与引用），这一点由 D2 的列类型加仓库方法签名保证；**换封面 / 换字幕这类「改值」也走它**（触发器只兜删除，不兜改值）。

回填（`d3/<属主表>` 段）：清单里 `ledger` 标为受管的列，值解析为 `fushi-root://`、根是 `documents` / `support` / `androidAltDocuments`、且落在 lifecycle 为用户数据的 `StorageArea` 里 → `INSERT OR IGNORE` 文件行 + 引用行；JSON 列（`playlist_json`、`audio_paths_json`）逐成员。落不进任何区域的值只计数写进 `detail_json`，不记账。

回收：引擎 `ManagedFileReclaimer`（每个宿主一个后台 worker，事件唤醒），删 `pending_delete` 的文件后删行；删失败（被占用）保持 `pending_delete`、`attempts + 1`、记 `last_error`，等下一次唤醒或下次启动，**删掉** `video_storage.dart:330-360` 的 6 × 40 ms 原地重试与 `video_book_repository.dart:1860-1897` 每次删除全表 `listAll` 求幸存引用集。对账（降频后台）：发现「未登记」与「账本有、磁盘无」（置 `missing`），存储页总量用账本 `bytes`、明细同源，BUG-2096 的两套口径合一。

去向：两张表设备本地（不进备份 / 同步 / Profile）；恢复后由首轮对账按 `StoredPath` 重建（恢复出的库里路径列就是事实来源）。

### 3.3 E3 来源成员表 `source_entries`

审计：library-model/source-membership-table（修正版：缺失策略按宿主取值，app 视频沿用 BUG-4055 B「保留行」，服务端沿用 `pruneMissing`；新表排除出 Profile、同步、备份）。

| 表 `source_entries` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `source_id` | INTEGER | NOT NULL，FK → `media_sources.id` ON DELETE CASCADE | |
| `rel_path` | TEXT | NOT NULL | 相对来源根，`/` 分隔；整根是一卷时为 `.`（沿用 `bookSourceRelPath`，`book_library_prune.dart:49`） |
| `entry_role` | TEXT | NOT NULL | `primary`（认领了条目）/ `sidecar`（归组单元的附属：字幕、cue、封面）/ `rejected`（开包判定不是本类，原「负向表」） |
| `media_type` | TEXT | NOT NULL | `book` / `manga` / `audiobook` / `video` / `music` / `game` |
| `media_uid` | TEXT | NULL | `primary` / `sidecar` 必填：`epub_books.uid`、`video_books.book_uid`、`audiobook_identities.audiobook_id`、`music_tracks` uid、`galgames.id` 的文本 |
| `unit_signature` | TEXT | NULL | 只在 `primary` 上：归组单元全部成员 `(rel, size, mtime)` 的签名（E5 修正版的增量单位）；原「内容签名表」的值原样搬入 |
| `size_bytes` | INTEGER | NULL | |
| `mtime_ms` | INTEGER | NULL | |
| `content_fp` | TEXT | NULL | `rejected` 的判定指纹；传输声明 mtime 不可靠时 `primary` 也写 |
| `state` | TEXT | NOT NULL DEFAULT `present` | `present` / `missing` |
| `first_missing_at` | INTEGER | NULL | |
| `last_seen_scan_id` | INTEGER | NULL | 对应 `media_sources.last_scan_id` |
| 主键 | | `(source_id, rel_path)` | 索引 `(media_type, media_uid)`、`(source_id, state)` |

`media_sources` 加列 `last_scan_id INTEGER NOT NULL DEFAULT 0`（每轮扫描 +1；一轮结束后一句 `UPDATE ... SET state = 'missing' WHERE source_id = ? AND last_seen_scan_id < ?`）。

回填（`e3/source/<id>`，每个来源一个事务）：

| 来源 | 旧数据 | 映射 |
|---|---|---|
| 书 / 漫画 / 有声书目录 | 偏好 `media_source_scan_index_<id>` 的快照 JSON（认领表、负向表、签名表）+ 日志键 `media_source_scan_index_<id>~<rel>` 覆盖（`book_library_prune.dart:36-45` 的读法：先快照再按日志覆盖） | 认领 → `primary`，负向 → `rejected` + `content_fp`，签名 → `unit_signature`；有声书来源的 uid 换成 `audiobook_identities.audiobook_id`（i1 已跑）；搬完删这些键（同事务） |
| 游戏 | 同一键族，uid 里装的是 `galgames.id`（`game_source_scanner.dart:157-204`） | `media_type = game`，`media_uid = id` 文本 |
| 视频 | `video_books.source_id` + 路径（d2 后已是 `fushi-src://<id>/<rel>`）；`playlist_json` 成员 | 每个文件一行 `primary`（多集共享同一 `media_uid`）；路径不在该来源下的行不回填（下次扫描自然认领） |
| 音乐 | `music_tracks.source_id` + `path`，`deleted_at` 非空 = 软删 | `primary`；软删行 `state = missing` |

`unit_signature` 的旧值格式与新扫描器算法不同时，新扫描器的结果是「签名变了 → 去比库里的行」，只付一次重比对成本，不会重导入。

替代并删除：`BookSourceIndex` 的偏好存取与日志 / 检查点（`source_library_scanner.dart:517-520`）、游戏对 `BookSourceIndex` 的借用、`video_library_prune.dart` 与 `book_library_prune.dart` 的两套「枚举 + 对账」（统一成查 `state = missing`）、扫描时整表 `listAll` 两次（`source_library_scanner.dart:3507,3763`）。新登记 `PrefKeyFamily.retired` 收住 `media_source_scan_index_`。

E1（扫描器进引擎）还没做，所以本 PR 在 `fushi_engine` 建 `SourceEntryStore`（唯一读写口），app 的 `source_library_scanner.dart` 与服务端 `library_scanner.dart` 都改用它；扫描器本身的合并留给 E1，不在本批顺手做。

### 3.4 E5 入库后增强队列

审计：library-model/enrichment-owned-by-ui-and-no-incremental（修正版：增量单位是归组单元；传输声明 mtime 不可靠时退回全量比对）。

| 表 `library_enrichment_jobs` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `job_id` | INTEGER | PK AUTOINCREMENT | |
| `unit_type` | TEXT | NOT NULL | `video` / `audiobook` / `music` / `book` |
| `unit_uid` | TEXT | NOT NULL | |
| `job_kind` | TEXT | NOT NULL | `cover` / `specs` / `fingerprint` / `cue` |
| `state` | TEXT | NOT NULL DEFAULT `pending` | `pending` / `running` / `failed`；做完即删行 |
| `input_signature` | TEXT | NULL | 入列时归组单元的签名；`failed` 且签名未变 = 不再尝试（取代会话级 `CoverBackfillLedger`，失败从此跨重启记住） |
| `attempts` | INTEGER | NOT NULL DEFAULT 0 | |
| `last_error` | TEXT | NULL | |
| `claimed_by` | TEXT | NULL | worker 标识；开库时把 `running` 复位为 `pending`（进程退出后不可能还在跑） |
| `created_at`, `updated_at` | INTEGER | NOT NULL | |
| 唯一 | | `(unit_type, unit_uid, job_kind)` | |

没有「过一会儿再试」的列：失败是终态，直到单元签名变化（文件被换、补了 sidecar）或用户显式「重新获取」才重新入列。

回填（`e5/seed`）：本地视频（`video_path` 是 `fushi-root://` / `fushi-src://` 本地传输 / `fushi-ext:`）且 `cover_path IS NULL` 的行入列 `cover`。

宿主：app 在服务装配处起 worker（不挂页面），删 `HomeVideoPage._maybeBackfillCovers`；服务端在 runtime 起 worker，删 `library_scanner.dart:378-384` 扫描循环里的逐文件 `extractVideoCover`。表设备本地。

### 3.5 F5 状态搬出偏好表

审计：database/prefs-table-as-state-store（修正版：第一步先列全 `prefs_version` 读者逐个确认）。

**第一步（不改数据）**：`setPref` / `setPrefs` / `compareAndSetPref` 写入的键全部是 `PrefKind.state` 时不调 `_bumpPrefsVersion`（`database_prefs_media.part.dart:281`）；未登记的键按 setting 处理（保守）。类别从 `DatabaseHostContext.prefRegistry` 读，不依赖还没落地的 F2。读者逐个确认，结论写进 PR 描述：`popup_main` 的 `refreshPrefCacheIfChanged`（`app_model.dart`）、`profile/profile_repository.dart`、`migration/migration_importer.dart`、`profile/extension_profile_adapter.dart`、`models/preferences_repository.dart`。

**第二步（本批搬走的键族）**：

| 键族 | 去处 | 所属段 |
|---|---|---|
| `audiobook_pos_` / `audiobook_pos_at_` | `audiobook_progress` | i2 |
| `audiobook_delay_` / `audiobook_delay_at_` / `audiobook_speed_` / `audiobook_volume_` / `audiobook_follow_` / `audiobook_image_pause_` | `audiobook_playback_settings` | i2 |
| `audiobook_health_overlay_` | `audiobooks` 的 health 四列（`health_kind_raw` / `match_rate_pct` / `health_reason` / `health_measured_at`，见 §3.8 落地偏离） | i2 |
| `video_remote_position_` / `_at_`（含 `#ep<n>`）、`video_remote_completed_` / `_at_`、`video_duration_ms_` | `video_progress` | h1 |
| `srt_book_audio_missing_dismissed_`、`srt_book_detached_audio_paths_` | `srt_books` 新列 `audio_missing_dismissed_paths_json` / `detached_audio_paths_json`（P0 落地，见 §3.7） | i1 |
| `media_source_scan_index_` 及其 `~` 日志键 | `source_entries` | e3 |

搬走的键族在登记表里改成 `PrefKeyFamily.retired(movedTo: ...)`：只允许 v183 段读，任何写入口遇到它直接抛（编程错误）；设置同步、Profile 快照导入、备份合并收到这些键一律丢弃（旧版对端仍会发，见 §5）。`z99/verify` 断言它们在 `preferences` 与 `profile_settings` 里零行。

**P0 落地（拦截的单一实现）**：退役判定只认 fushi_core 的 `kV183RetiredPrefKeyFamilies`（`retired_pref_families.dart` 的 `v183RetiredPrefFamilyOf`），不经任何开库上下文的登记表（测试库是空登记表，也照样拦）；各项 PR 只往这份列表加族、删掉 app 登记表里原来的声明。消费点：

- 库的偏好写入口：`FushiDatabase._recordPrefWrite`（每个写入口——`setPref` / `setPrefs` / `compareAndSetPref` / `insertPrefIfAbsent` / `setPrefIfNewer` / `putPrefRowUnstamped` / `writePrefRowsDirect` / `PrefsCore` 乐观写——都经它）写退役键（值非 null）抛 `StateError`，所在事务整体回滚；删除照常放行。
- Profile 入站：唯一准入判据 `isAcceptedProfileSettingEntry`（Profile JSON 导入、服务端寄存共用）丢弃退役键的 pref 行。
- 设置同步与备份合并的可移植设置：判定走 app 登记表，退役族按 `PrefPolicy.local` 登记（app / 服务端登记表都展开这份列表），不收；备份合并的源库先迁到当前 schema 再 ATTACH，旧版备份里的退役键已被 v183 段搬走，`_adoptMissingPreferences` 不会见到它们。
- `z99/verify` 的零行断言同样直接遍历这份列表。

守卫：`packages/fushi_core/test/v183_retired_pref_keys_guard_test.dart`（每个写入口按族拒写）、`packages/fushi_engine/test/profile/profile_setting_admission_test.dart`（准入丢弃），都按列表逐族遍历，族一加进来自动覆盖。

本批**不搬**、留在偏好表按 `state` 不抬版本号的键族：视频的逐条播放偏好（`video_remote_delay_` / `audio_track_` / `secondary_*`、`video_volume_`、`video_speed_`）以及 `tts_resume_`、`airing_calendar_`、`updates_last_check_`、`video_danmaku_episode/`、`music_lyric_coverage_`、`spread_match:`、`gal_*`。取舍见 §10 Q3。

**F5b 盘点后留在偏好表的状态键族（集成方 2026-12-05 拍板采纳，拍板台 `design-b3-f5b-st-*`）**

判据（逐族套用）：按**内容实体逐条增长**的状态（每条视频 / 每本书 / 每个游戏一行，条目越多键越多）才搬专用状态表——这类状态在 KV 表里没有外键、删不干净、备份和同步只能按键名猜归属；按**本机 / Profile / 来源 / 提供方**这类小集合计数的标记，条目数有上界、生命周期跟设备走，留在偏好表由登记表的策略（设备本地、凭据）管，不进 v183 迁移。今后新增状态键族照同一判据定去向，未写去向的族由 `fushi/test/prefs/state_pref_family_disposition_guard_test.dart` 拦下。单一真相源：`packages/fushi_core/lib/src/database/migrations/v183/state_family_dispositions.dart`。

| 键族 | 去向 | 理由 |
|---|---|---|
| `<导入类型>/last_picked_file` | 留 | 一种导入类型一个键（有上界），值是本机外部路径，不挂内容实体 |
| `mining_tts_fallback_voice::<profile>` | 留 | 按 Profile 停放的 TTS 兜底声音，设备本地，本质是设置 |
| `music_scan_parser_revision::<source>` | 留 | 按来源的解析修订号，丢了只触发一次重解析，可重算 |
| `srs_day_rollover_pending::<profile>` | 留 | 按 Profile 的待补写日界，一次性标记 |
| `srs_day_rollover_seen::<profile>` | 留 | 按 Profile 最后采纳的日界修改记录 id |
| `sync_online_library_peer:<device>` | 留 | 互联在线源条目清单信箱，按对端设备计数 |
| `media_source_secret_<source>` | 留 | 来源凭据（不进备份 / 快照 / 同步）；挪进系统密钥库是另一件事 |
| `<site>_book_series_merge_declined_v1` | 留 | 追番「不合并」名单，一个追踪站点一个键 |
| `bookmarks_<旧 bookKey>` | **搬**（例外，确认做） | 遗留偏好书签按书逐条增长：v183 f5b/state 段一次并进 `bookmarks` 表、整族退役（PR #4805） |

### 3.6 H1 `VideoProgressStore`

审计：video/video-progress-single-store（修正版：`ProgressPolicy` 按后端取门槛；completed 镜像一起收；读侧改调 store）。

| 表 `video_progress` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `video_uid` | TEXT | NOT NULL | 本地 = `video_books.book_uid`；远端 = `RemoteVideoInfo.id`（两者本来就是同一命名空间，`fushi_library_host_service.dart` `videoRemotePositionPrefKey` 注释） |
| `episode_index` | INTEGER | NOT NULL DEFAULT 0 | 远端播放列表按集；本地合集成员各自是独立 uid，恒 0 |
| `position_ms` | INTEGER | NOT NULL DEFAULT 0 | |
| `position_at` | INTEGER | NOT NULL DEFAULT 0 | LWW 戳；0 = 时刻未知（与 `preferences.updated_at` 同一约定） |
| `duration_ms` | INTEGER | NULL | |
| `completed_at` | INTEGER | NULL | 毫秒 |
| `completed_stamp_at` | INTEGER | NOT NULL DEFAULT 0 | 看完标记（含显式取消）的 LWW 戳 |
| 主键 | | `(video_uid, episode_index)` | 无外键：远端条目在本机没有行 |

`video_books` 删除 `last_position_ms`、`last_played_at`、`completed_at`（SQLite ≥ 3.35 的 `ALTER TABLE ... DROP COLUMN`；PR-0 的测试断言打包的 SQLite 版本满足，PR-H1 用 `PRAGMA index_list` 确认这三列不在任何索引里）。`current_episode` 是播放列表的选择游标，不是进度，留在 `video_books`。

回填（`h1/progress`，一个事务）：

1. 本地行：`(book_uid, 0)` ← `last_position_ms`、`position_at = last_played_at ?? 0`、`completed_at`（drift `DateTimeColumn` 默认存 Unix 秒，换成毫秒）。
2. 偏好键 `video_remote_position_<uid>[#ep<n>]` 与 `_at_` → `(uid, n)`；与第 1 步撞键时按 `position_at` LWW，平局保留第 1 步（本机行）。
3. `video_remote_completed_<uid>` / `_at_` → `completed_at`（值 0 = 未看完）/ `completed_stamp_at`，与行上的 `completed_at` 按戳合并。
4. `video_duration_ms_<uid>` → `(uid, 0).duration_ms`（键无集号后缀）。
5. 这些键族是随 Profile 的（`app_pref_keys.dart:649-774`），**非活动 Profile 的快照里也有值**：`profile_settings` 里同名键一并参与上面的 LWW 合并，然后从 `preferences` 与 `profile_settings` 删掉（§10 Q2）。
6. 删三列。

运行期：`fushi_engine/lib/media/video/progress/video_progress_store.dart`，入口 `record(key, pos, {source})`（内部合并成「每秒至多一次、单事务、一次通知」，门槛按 `ProgressPolicy`）、`resumePoint(key, {remoteSnapshot})`（唯一 LWW）、`watch(keys)`。删除 `video_fushi_page.dart` 的 `_persistLibraryPosition` / `_persistRemotePosition` / `_persistKnownDuration`、`web_video_fushi_page.dart` 的 `_persistPosition`、`video_fushi/web_source.part.dart` 的 `_persistWebPosition`、控制器三处重复守卫、`remote_video_resume.dart` 每次偏好变更都前缀扫描的 `watchLocalRemoteVideoPositionsChanged`。`VideoProgress` 构造器私有，只有 store 产出；`updateVideoBookPosition` 不再从引擎导出。

**为什么不做总方案的「旧偏好键单点双写」**：互联 host 的视频清单、位置端点传的是 `positionMs` / `positionUpdatedAtMs` 等类型化字段（`fushi_library_host_service.dart:3118-3125`），对端从不读本机偏好键；这些键离开本机只有两条路——备份包里的整库（新版包旧版读不了，§4）和设置同步 / Profile 快照（它们是随 Profile、可同步的设置类键，旧版对端照发，本机丢弃；本机不再发，进度改由互联进度通道走，本来就是那条通道在同步）。双写没有读者。

服务端：host 端点与 `sync_orchestrator` 改读 / 写 store；服务端库里客户端经 host 写进来的这几族偏好键由同一个 v183 段搬走。

### 3.7 I1 有声书单一身份

审计：audiobook-asr-audio/audiobook-dual-entity（修正版：两表保留、新增稳定 id 与绑定判别；wire 继续收发旧 bookKey / uid，边界换算；配对行暂不停写）。

| 表 `audiobook_identities` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `audiobook_id` | TEXT | PK | 见下方派生规则 |
| `text_binding` | TEXT | NOT NULL | `epub` / `standalone_srt` / `manga` |
| `book_key` | TEXT | NULL | `epub` / `manga` 绑定的正文书 |
| `srt_uid` | TEXT | NULL | `standalone_srt` 的 `srt_books.uid` |
| `progress_key` | TEXT | NOT NULL UNIQUE | 互联 / 云同步 / 旧偏好键用的那个身份：`book_key` 非空取它，否则 `srt_uid`（与 `local_library_host_service/audiobooks.part.dart` 的 `identity` 同公式） |
| `created_at` | INTEGER | NOT NULL | |

`audiobooks`、`srt_books` 各加 `audiobook_id TEXT NOT NULL DEFAULT ''`（`audiobooks` 上部分唯一索引 `WHERE audiobook_id != ''`，`srt_books` 普通索引）。`srt_books` 另加 `audio_missing_dismissed_paths_json TEXT NULL`、`detached_audio_paths_json TEXT NULL`（都是 `StoredPath` 文本形态的 JSON 数组），吸收 `srt_book_audio_missing_dismissed_` / `srt_book_detached_audio_paths_` 两族。

> P0 落地偏离：初稿写的是 `audio_missing_dismissed_at INTEGER NULL`。v182 的语义是「用户关掉的是**这一组**音频路径的缺失提示，路径换了重新提示」（`SrtBookMissingAudio.isDismissed`），时刻表达不了，所以存关闭时的那组路径；NULL = 没关过。

派生规则（建行时算一次、之后不重算）：有正文书 → `bk:<bookKey>`；纯字幕书 → `srt:<uid>`。确定性派生的好处：段可重入（同一输入同一结果）、备份合并时两台设备对同一本书算出同一个 id，不需要 uid 重映射。

回填（`i1/identity`）：

| 旧形态 | 映射 |
|---|---|
| `audiobooks` 行（`book_key = K`） | `bk:K`；`text_binding` 按 `epub_books.format`（`manga` → `manga`，否则 `epub`） |
| `srt_books` 行 `book_key = K` 非空（含配对行 `srtbook_epub_K`，`epub_backed_srt_book.dart:18`） | 同一个 `bk:K` |
| `srt_books` 行 `book_key = ''` | `srt:<uid>`，`standalone_srt` |
| `srt_book_*` 两族偏好（后缀 = srt uid） | 写进对应 `srt_books` 行的新列；找不到行的删掉（属于已删的书） |

运行期：`AudiobookRepository.resolveSession(audiobookId)` 是唯一读口，返回 sealed `AudiobookTextBinding`；删 `audiobook_session_launcher.dart:53-108` `_pickSource` 的双表回退与现场伪造的 `Audiobook()..bookKey = srtBook.uid`、`SrtBookRepository` 的平行 CRUD、`repairMovedPaths` 的双表修复，同步 / 删除 / 备份里按 uid 与 bookKey 分别处理的分支改成先换算成 `audiobook_id`。配对行 `srtbook_epub_*` 本批照写（旧对端 `hasAudiobook` 要求两表齐备），停写条件：所有互联对端版本 ≥ 本批发版。

wire 不变：host 清单继续发 `bookKey` / `uid`，进出边界用 `audiobook_identities` 换算。

### 3.8 I2 有声书播放状态

审计：audiobook-asr-audio/audiobook-position-untyped-prefs（修正版：值语义保持全书毫秒，旧键只作对外兼容格式）。本批把「对外兼容格式」也去掉，理由同 §3.6：对外的是类型化字段，不是键名（`sync_manager.dart:1250-1258` 云同步传的是 `playbackPositionSec`；host 清单传 `positionMs` / `positionUpdatedAtMs` / `delayMs` / `delayUpdatedAtMs`）。

| 表 `audiobook_progress`（备份「进度」类别） | 类型 | 约束 | 说明 |
|---|---|---|---|
| `progress_key` | TEXT | PK | 与 `audiobook_identities.progress_key` 同口径；**不加外键**：远端有声书在本机可能没有行（`reader_history/remote.part.dart` 写穿的进度） |
| `position_ms` | INTEGER | NOT NULL DEFAULT 0 | 全书毫秒，语义不变 |
| `position_at` | INTEGER | NOT NULL DEFAULT 0 | LWW 戳 |

| 表 `audiobook_playback_settings`（备份「设置」类别） | 类型 | 约束 | 说明 |
|---|---|---|---|
| `progress_key` | TEXT | PK | 同上 |
| `delay_ms` | INTEGER | NULL | |
| `delay_at` | INTEGER | NOT NULL DEFAULT 0 | 与 `delay_ms` 同行原子写，BUG-4825 那类「值与戳分两次写」从结构上消失 |
| `speed` | REAL | NULL | |
| `volume` | REAL | NULL | |
| `follow_audio` | BOOLEAN | NULL | 吸收 `audiobook_follow_` 偏好（`audiobooks.follow_audio` 列是死数据，不吸收，见下） |
| `image_pause_sec` | INTEGER | NULL | |
| `updated_at` | INTEGER | NOT NULL | |

**I2 落地偏离（PR #4803）——健康度覆盖并回 `audiobooks`**：原表里的 `health_overlay_hidden BOOLEAN` 是把 `audiobook_health_overlay_` 的语义读错了。v182 `audiobook_repository.dart` 的 `updateHealthOverlay` 写的是一份对齐健康度 JSON `{kind,pct,reason,at}`，不是开关；读口 `resolveHealth` 的规则是「有覆盖用覆盖，否则用 `audiobooks` 行的 health 列」。所以这一族本质是 health 列的第二份真相，根本解是并回去：`i2/state` 把覆盖解码后写进对应 `audiobooks` 行的 `health_kind_raw` / `match_rate_pct` / `health_reason` / `health_measured_at`（与 v182 `_parseHealthOverlay` 读出的值一致，迁移后用户看到的健康度不变），找不到 `audiobooks` 行的覆盖丢弃并计数（`healthOrphaned`；v182 没有行就不显示健康度，同样不可见），`audiobook_playback_settings` 不设健康度列，`resolveHealth` 删掉，原先写覆盖的调用点改走 `writeHealth`。**去向变化**：健康度从此只在 `audiobooks` 行上，跟着同步资产包的有声书 manifest（`healthKindRaw` / `matchRatePct` / `healthMeasuredAt` / `healthReason`，字段原本就有）出境、按书库类别进备份；v182 时覆盖是不随 Profile / 不出境的本机偏好。健康度是对齐质量的度量，跟着对齐文件走才是对的，不另设开关。

用 `progress_key` 而不是 `audiobook_id` 作键：本机没有实体的远端书也要有进度，而它们只有 wire 身份。这也让 i2 段与 i1 段在数据上互不依赖（i2 也不读 `follow_audio` 列，见下条回填）。

回填（`i2/state`）：前缀去掉即 `progress_key`；`follow_audio` 只认偏好，偏好缺失即 NULL（读出缺省 true）；类型按 `PrefKey<T>` 声明的类型经 `PrefCodec` 解码（`pref_codec.dart`），解码失败的值丢弃并计数。随后删 `audiobooks.follow_audio` 列、删偏好键族（这些键不随 Profile，`profile_settings` 里不会有；`z99/verify` 兜底断言）。

**I2 落地偏离（PR #4803 复审）——`audiobooks.follow_audio` 列是死数据，直接删、不回填**：本节原写「偏好缺失时取 `audiobooks.follow_audio`」，与 §5「v182 行为只看偏好、从不读这一列」自相矛盾。v182 读口 `readFollowAudio` 是 `getPrefTyped('audiobook_follow_<k>', true)`，从不读列；列上的值出自 2026-04-18 Isar 时期的 PR8b（6c9d18b53b），次日 9695018f61 改存 KV 前缀键、缺省改为 true 后即废弃，v182 里唯一写者是同步资产包导入照抄对端陈旧值。按原文回填会把「列为 0、无偏好」的书从 v182 显示的「开」改成「关」，有损。落地：`i2/state` 不读该列，段里只 `DROP COLUMN`；布尔解码直接用 v182 同一个 `PrefCodec.decode<bool>`（带非布尔标签时回落缺省的值当读不出、不搬）。

删除：`audiobook_repository.dart:304-416` 的键拼接与两次 `setPrefTyped`、`backup_service.dart`、`backup_merge_engine.dart`、`restore.part.dart`、`sync_repository.dart`、`profile_keys.dart`、`fushi_library_host_service.dart:2024-2030,2794` 的手写 `audiobook_*` 前缀与 `LIKE` 扫描（同步、host 改按主键查表）。`cueAnchor` / `fileIndex + offset` 不在本批（只是新增字段，留给以后不需要再迁移的追加列）。

### 3.9 L1 漫画进度单表

审计：manga-ocr/manga-progress-two-tables（修正版提出惰性迁移、保留旧行到对端全部升级；本设计改为一次性迁移，理由见下）。

不加表。本地卷视为单章作品，章 key 用冻结常量 `kLocalVolumeChapterKey`（取值见 §10 Q1）。

回填（`l1/manga`）：对每个 `epub_books.format = 'manga'` 的书：

| 情况 | 处理 |
|---|---|
| 已有 `manga_chapter_states` 行，或 `source_metadata` 标为章节式在线条目（`raw['chaptered']`） | `reader_positions` 那一行是「上一章读到哪」的派生副本（BUG-1924），直接删 |
| 否则（本地卷、互联单卷） | `reader_positions(sectionIndex, charOffset, updatedAt)` → `manga_chapter_states(bookUid, kLocalVolumeChapterKey, last_page = sectionIndex, last_fraction = charOffset, updated_at)`；`completed_at` 非空的书同时写 `read_at`；然后删 `reader_positions` 行 |

为什么不按修正版做惰性迁移：修正版担心旧 host / 旧云客户端只认书级 `reader_positions`。但单章作品的书级值与章级值是**无损的同构投影**（页码 ↔ `sectionIndex`，千分比 ↔ `charOffset`），在 wire 边界上现算现发即可，旧对端看到的字段与现在一字不差；库里留一份可被同步方外部改写的书级副本，正是修正版自己指出的「又回到两份真相」。

运行期：`fushi_engine` 的 `MangaProgressStore` 是唯一读写口（`resume(bookUid)`、`save(bookUid, chapterKey, page, fraction, readAt)`）；书级同步（`interconnect_book_progress_sync.dart` 的单卷分支）与云通道收发时经 store 投影，删 `hostBookKeyOf` 的 `chaptered` 正反两次判定、`_landInterconnectVolumeChapter`、`sync_compare_dialog` 的 `_rowSyncsBookProgress` 特例、`book_continue.dart` 的 `mergeMangaChapterReadRecency`。`reader_positions` 的写入 API 改为只接受非漫画书（构造期判 `format`）。`raw['chaptered']` 是冻结名，只把读取方式收成 `OnlineMangaLibraryEntry` 的强类型字段，不改名。

### 3.10 M2 源偏好单一真相源与 LNReader 入库

审计：online-sources-browse/source-prefs-dual-truth、lnreader-handrolled-persistence（修正版）。

**源偏好（不改 schema）**：Drift `manga_source_preferences` 仍是唯一真值。`MihonManager` 内存里按 `(package, sourceId)` 缓存快照，失效挂在写这张表的那一个 DAO 方法上（不在各调用点手动失效；还原备份、清源数据、卸载扩展都经过它）。Android `MihonPreferenceBridge.writeSnapshot` 改调已经共编进 Android 的 `HostPreferenceSnapshot`（`android/app/build.gradle:83-85` 已把 `overlay/server/src/main/kotlin` 编进来），两端同为「Drift 变了才写」，删无条件 `editor.commit()`。桥协议不加 revision（修正版：台账已让重复写变成纯比较）。

**LNReader 入库**（推翻 `docs/agent/online-sources.md` 第 2 条「仓库与已装插件落 `state.json`、不进 Drift」，§10 Q4）：

| 表 `lnreader_stores` | 类型 | 约束 |
|---|---|---|
| `index_url` | TEXT | PK |
| `name` | TEXT | NOT NULL |
| `sort_order` | INTEGER | NOT NULL |
| `added_at` | INTEGER | NOT NULL |

| 表 `lnreader_plugins` | 类型 | 约束 | 说明 |
|---|---|---|---|
| `plugin_id` | TEXT | PK | |
| `name`, `site`, `lang`, `version`, `url`, `icon_url`, `store_url` | TEXT | NOT NULL | 与 `LnReaderInstalledPlugin`（`lnreader_models.dart:146-157`）逐字段对应 |
| `enabled`, `pinned` | BOOLEAN | NOT NULL | |
| `merge_line_breaks` | BOOLEAN | NOT NULL DEFAULT false | 源级「合并段内换行」开关（拍板台 zCkIxtnwcV）；初稿漏了这一列，补上后才真正逐字段对应 |
| `sort_order` | INTEGER | NOT NULL | |
| `installed_at` | INTEGER | NOT NULL | |

| 表 `lnreader_plugin_storage` | 类型 | 约束 |
|---|---|---|
| `plugin_id` | TEXT | NOT NULL，**不挂外键**（见下） |
| `storage_key` | TEXT | NOT NULL |
| `value_json` | TEXT | NOT NULL |
| `updated_at` | INTEGER | NOT NULL |
| 主键 | | `(plugin_id, storage_key)` |

`lnreader_plugin_storage` 不挂外键（初稿写的是 FK → `lnreader_plugins` ON DELETE CASCADE，M2b 落地时改掉）：卸载默认保留登录态、重装后接回（v182 的 `uninstall(clearData: false)`），级联会把它删掉；且 v182 盘上确有「已卸载但留着 `storage/<id>.json`」的插件，`PRAGMA foreign_keys = ON` 下 `INSERT OR IGNORE` 挡不住 FK 违规，导入事务会每次失败。与 `manga_source_preferences` 不挂 `manga_extensions` 同一做法；只有清数据卸载（`clearData: true`）才在同一事务里删存储行。这类无主存储导入时 `plugin_id` 就是 v182 的安全文件名，重装时由 `LnReaderStateStore.upsertPlugin` 认领到真实 id 下。

插件源码 `plugins/<id>.js` 与 `cookies.json` 留在磁盘；卸载 = 一个库事务删插件行（清数据时连同存储行）+ 删 `.js`。`state.json` 里的「旧内置仓库迁移已做」标记（`lnreader_manager.dart:22`）**不搬成偏好键**：迁移判据 `migrateLegacyBuiltinLnReaderStore` 只在导入时跑一次，导入后仓库表就是唯一真相，这个标记没有读者（F5 盘点偏好键时不要补出它）。

导入（宿主步骤 `m2/lnreader_import`，失败策略 `retryByConsumer`，见 §2.5）：读 `state.json` 与 `storage/*.json`，一个事务写三张表 + 账本；提交后把 `state.json` 改名为 `state.json.imported-v183`、`storage/` 改名为 `storage.imported-v183`（保留到下个正式版）。「读失败时步骤不完成」只算**读不出来**（IO 异常：占用、权限、磁盘错误）：步骤不完成，LNReader 面显示类型化的「状态读取失败」（不是空态）加重试（重试走执行器的 `runStep`），下次启动该步骤从头再跑。**内容坏**不算失败，与 v182 遇坏文件「留底、按空起」一致：文件不是 JSON 对象，或是 JSON 对象但项 / 字段类型不对（`installed` 项的 `sortOrder` 是字符串、`stores` 不是数组等），都记进快照的 `unreadable`、写进账本 `detail_json`，能导的照导（类型不对的字段按缺省值导入），步骤照常完成，原文件随改名留底。旧文件是不可信输入，解析只做类型检查、不做类型断言——断言抛出的 `TypeError` 是 `Error`，会绕过 `retryByConsumer` 的隔离拖垮整个初始化。删除 `_readJsonObject` / `_quarantine` / `_writeChains` / `_writeAtomically` 与各消费端的 `ensureReady` / `stateError` 分支（`lnreader_manager.dart:117-370`）。

三张表的备份去向与现在 `<数据根>/lnreader/` 目录的去向保持一致（PR 里核对 `table_rules.part.dart` 与备份打包清单后登记），不借机改变。

### 3.11 N1 删旧 JSON 计划系统

审计：downloads-torrent/dual-download-job-systems（修正版执行顺序）。不改 schema。

1. 所有 `AnimeDownloadPlan` 写入端改成 `pipeline.enqueue`：`anime_download_dialog.dart:1247-1263` 新建与 `:2925-2950` `_retryPlan`、`download_actions.dart:150-185` 通用磁链推送（书 / 有声书 / 游戏）、`anime_download_subscription.dart:668-697` 旧订阅（并入 `VideoDownloadSubscriptionService`）、`browse_page.dart` 的 `DownloadTaskSource.legacy` 分流、`media_collection_detail_page.dart`、`media_link_opener.dart` 的对话框入口。
2. 删 `anime_download_service.dart`、`anime_download_plan.dart`（只留导入器需要的解码）、`anime_download_subscription.dart`、`anime_download_importer.dart`、`anime_download_subtitle_resolver.dart`、`ctl_anime_download_routes.dart` 与 `app_model.dart` 里的装配；内置引擎维护 tick 改挂管线（BUG-5160 的同类缺口一并消失）。
3. 宿主步骤 `n1/legacy_plans_final`：旧版本留在 `plans/` / `subscriptions/` 的文件由 `VideoDownloadLegacyImporter`（`video_download_legacy_importer.dart:118-160`，已按文件崩溃安全）最后导一次，账本写完成；此后导入器不再运行，代码在下一个正式版删除。顺序上写入端先删光（第 1、2 步与第 3 步在同一 PR），不存在「已打标记但还有旧入口在写」的窗口。
4. 守卫：`fushi/lib` 里 `addTorrent` 只允许出现在后端实现文件（`interconnect_torrent_engine_backend.dart` 等）与管线。

Jimaku 意图、非视频内容种类已被导入器映射进 `video_download_jobs` / `video_download_job_subtitles`（`video_download_legacy_importer.dart:293-397,428`），不需要加列；PR 用一份带 `subtitlePending` / `subtitleAlignPending` / 非视频 `contentKind` 的计划文件做回归。

### 3.12 B5 host 身份

审计：interconnect-client/host-identity-recipes（修正版：不自造 id；已有伪 id 键、凭据哈希基线键读时归一；拿到真实 hostId 时单事务补行并迁移词典元数据、profile 键与基线槽）。

不改 schema，不进 v183：存量里没有真实 hostId 可补，自造 id 正是修正版否掉的做法。

- `HostIdentity`（`fushi_engine` 纯 Dart）：sealed，`HostIdentity.hostId(id)` / `HostIdentity.credentialScope(tag)`；`HostIdentity.of(FushiClientUrl, candidates)` 是唯一的身份口径。删除 `remoteDictionaryHostIdOf` 的 URL 分支（`sync_repository.dart:182-194`）、`video_remote_client.dart:73` 与 `remote_book_source_host.dart:37` 的自造口径、`InterconnectHostRef.legacyUrl`；守卫禁止 `hostId ??` 与 `.hostId == null` 出现在 `HostIdentity` 之外。
- 领养事务 `adoptRealHostId(url, hostId)`：在一个库事务里补 `FushiClientUrl.hostId`（偏好 JSON）、把 `remote_dictionary_metadata.host_id` 从 URL 伪 id 改为真实 id、改 profile 键（`profile_repository.dart` `remoteDictionaryHostIdOfProfileKey`）、把 `sync_baselines` 的凭据作用域槽并入 hostId 槽（沿用现有 `predecessorTags` 语义，`interconnect_sync_backend.dart:629-650`）。重复调用是空操作。
- 「按 host 显式绑定会话、多 host 逐台同步」是用户可见的范围扩大，修正版已要求单列拍板，不在本批。

**落地偏离（B5 实现 PR #4751 回写，复审 nit）**：实现与上面两处不同，都比原设计更彻底，仍不自造 id。

- **规范键的选法**：按 host 记账的键只有一个规范键 `HostIdentity.key`。hostId 身份取 hostId；凭据作用域的 key 不是 `credentialScope(tag)` 的标签，而是同一份凭据、认不出 hostId 的老地址里**地址伪 id 字典序最小**的那一条（与列表顺序无关；只有一条老地址的 host 升级前后键不变，存量最多的形态零变化）。凭据标签只进基线槽（`baselineTag`）。
- **归并时机：启动归并 + 写口归并，不做「读时归一」**。旧口径「每条地址各自的伪 id」落库的键是这台 host 的别名（`HostIdentityBook.legacyKeysOf`）。两个时机把别名、前任键在一个库事务里并进规范键（`hostKeyMerges` → `host_keyed_state.dart` 的 `mergeHostKeyedState`），读侧只认规范键，不在每个读点各做一遍归一：
  - **写口**：配对事实唯一写路径 `SyncRepository._updatePairing` 在写配对列表的同一事务里按写入前后两本账归并（学到 / 认领到 hostId、换凭据、规范键随老地址增删而变）。原设计的 `adoptRealHostId` 就是这条写口的一个特例，不另设入口。
  - **启动**：`AppModel` 在仓库装载后、按 host 记账的服务启动前调一次 `SyncRepository.settleHostKeys()`，收编升级前就存在、不会经历任何一次写入的别名（被认领的老地址、同一凭据下的多条老地址）。幂等。
  - **会话跟随**：`InterconnectSyncBackend` 单例跟随配对写入广播（`fushiClientUrlsRevision`）重读账本、重算已选候选的身份；身份变了自增作用域序号，在途钉住调用放弃，之后的写入落到新键。
- **启动归并失败的降级**：`settleHostKeys` 失败只记日志、不挡启动（捕获后继续运行，有意为之）。代价是别名名下的状态在下次启动归并成功前读不到（数据还在别名键下，没有被删；归并时同一行在规范键下已存在则以规范键为准），下次启动重来。挡启动换来的是整个 app 打不开，比暂时读不到几条按 host 记账的偏好更糟。
- **残留**：复习库（SRS）的同步目录键在 SRS store 里，够不到配对库的事务，登记为 BUG-5720（升级当下就会对两类用户触发一次整库重传，见该文件）。

## 4. 备份格式与兼容

### 4.1 app 备份

| | 旧包（formatVersion 缺省 = 1，schema ≤ 182） | 新包（formatVersion = 2，schema = 183） |
|---|---|---|
| 新版导入 | 包内库用 `DatabaseHostContext.forBackupBlob(meta)` 打开，v183 全段跑一遍；路径按**源设备**根转成 `StoredPath`，之后在本机自然解析 | 直接用；库里路径一个字节不改 |
| 旧版导入 | — | 被现有 schema 门拒绝（`backup.part.dart:1091`；ctl 入口 `ctl_data_routes.dart:245,419`）；绕过门直接开包内库也会触发降级保护（`database.dart:1636-1652`）。不会静默悬空 |

新包的 `BackupMeta` 变化（只增字段、去掉不再写的字段）：

- 加 `formatVersion: 2`。新版读到比自己认识的更大的 `formatVersion` 显式拒绝。
- 不再写 `booksRoot` / `audiobooksRoot` / `fontsRoot` / `localAudioRoot` / `gameCoversRoot`（读旧包时仍解析，只用来构造 `forBackupBlob`）。
- `videoFiles`（源绝对路径 → 包内路径）换成 `externalFiles`：键是 `fushi-ext:` 值，值是包内路径。恢复时外部文件解到用户选的目录，**只改这些行**的 `fushi-ext:` 值（外部文件天然要改写，这不是旧意义上的全库改写）。
- 包内文件布局不变（按类目目录打包），类目 ↔ `StorageArea` 的对应从 D1 登记表派生，不再手写。

`forBackupBlob` 的源设备根：`documents = dirname(booksRoot)`（`booksRoot` 是 `<documents>/hoshi_books` 或 `fushi_books`）、`support = localAudioRoot`、`gameCoversRoot` / `audiobooksRoot` 作为额外校验；字段缺失的旧包只剩 `legacyHints` 的容器模式匹配，其余落 `fushi-ext:`（与现在「前缀对不上原样保留」一致，不会更差）。

合并导入：文件名里带本机行 id 的受管文件（`game_covers/<galgames.id>.<ext>`）随 id 重映射改 rel，这与现在一样是合并引擎的职责（审计修正版 (1)），本批不改命名方式。

### 4.2 服务端备份

`kServerBackupFormatVersion` 2 → 3（`server_backup.dart:50`）。3 的含义：库内路径是 `StoredPath`，恢复到另一个 `data_dir` / 换挂载点不需要任何改写（`server_backup.dart:343-346` 只改配置里的 `data_dir`，现在就是这样，只是从此库也是对的）。读 2：解包后开库时由 v183 以**包里记录的源 `data_dir`** 为根改写（包内配置里就是备份机器的 `data_dir`，`server_backup.dart:398` 在覆盖成本机值之前先读出它）；读到大于 3 的拒绝。

### 4.3 Profile 快照、设置同步、配置导出

都是偏好键形态的自由映射：本批搬走的键族不再出现；旧版对端发来的这些键按 `retired` 丢弃。没有字段改形。

## 5. wire 影响（只增不改）

| 面 | 变化 |
|---|---|
| 互联 host 端点（书 / 视频 / 有声书 / 漫画进度、清单） | 无。进度字段本来就是类型化值；路径类字段边界上解析成绝对路径再发；单卷漫画书级进度由章状态无损投影 |
| 互联配对 / 能力 | 无（B5 用现有配对与能力里公布的 hostId） |
| 云同步（Drive 进度文件） | 无（有声书仍是 `playbackPositionSec`；漫画经投影） |
| 设置同步 / Profile 快照 | 删掉已退役键族（自由映射里少几个键，旧对端不受影响），入站丢弃 |
| 同步资产包（有声书 manifest） | 删 `followAudio`（I2，PR #4803）：只出境、没人读的字段——v182 读端 `_nullableBool(audiobook, 'followAudio')` 缺字段写 null，而 v182 行为只看偏好、从不读这一列，旧对端零影响。是本批唯一一处「删」wire 字段，登记在此 |
| app 备份 | `formatVersion` 新增；`*Root` 不再写；`videoFiles` → `externalFiles` |
| 服务端备份 | `formatVersion` 3 |
| ctl / CLI | 输出里的路径在边界解析成绝对路径；备份元数据线上形态（`ctl_data_wire.dart:93`）加 `formatVersion` 字段 |
| Mihon 桥（Android / 桌面 sidecar） | 协议不变；Android 侧写入语义改为与桌面相同的台账（两端随 app 同包发布，无外部兼容负担） |
| LNReader 运行时 | 无 |

## 6. 服务端库同步改动汇总

| 文件 | 改动 | 所属 PR |
|---|---|---|
| `packages/fushi_server/lib/src/server_runtime.dart` | 开库传 `DatabaseHostContext`（`ServerPaths` 的根 + 服务端偏好登记表）；启动任务表加 `d2/layout_server`；起 E5 worker、D3 回收器 | P0（上下文）、D2-server、E5、D3 |
| `packages/fushi_server/lib/src/server_paths.dart` | 向 `fushi_core` 的 `rootRegistry` 注册根（§3.1 落地偏离）；词典区域与 app 同布局 | D2-server |
| `packages/fushi_server/lib/src/backup/server_backup.dart` | manifest 3；读 2 时的源根 | D2-server |
| `packages/fushi_server/lib/src/library_scanner.dart` | 改用 `SourceEntryStore`；删逐文件抽封面；`pruneMissing` 改查 `state = missing` | E3、E5 |
| host 端点（引擎内，与 app 当 host 共用） | 改读 `VideoProgressStore` / 有声书两张表 / `MangaProgressStore` | H1、I2、L1 |
| `docs/agent/server-parity-gaps.md` | 删掉「服务端没有路径重定位」一类缺口条目 | D2-server |

服务端没有 LNReader、没有旧 JSON 下载计划，M2b、N1 不涉及。

## 7. 测试策略

全部在 PR-T 建好框架，各项 PR 往里加自己的用例。

1. **v182 发版 fixture**：工具 `tool/db_fixture/dump_release_fixture.dart --ref v3.4.2`（在临时 worktree 里用该 tag 的 `fushi_core` 新装一个库，再用原始 SQL 灌种子数据），产出 `packages/fushi_core/test/fixtures/v182_release.sql` 并入库冻结。种子覆盖每个迁移面：10 种路径 JSON 形态、每个根各一条（含 iOS 旧容器 UUID、Android 两种包路径别名、落选书库根、外部路径、`content://`、`http(s)`）、`profile_settings` 里多个 Profile 的同名进度键、有声书三种形态与配对行、`#ep<n>` 远端进度、本地 / 章节式 / 互联单卷漫画、扫描索引快照 + 日志覆盖、负向表与签名表、游戏借用索引、带 `source_id` 的视频与播放列表、软删音乐。
2. **结构等价守卫**：fixture 升级到 183 与 `onCreate` 新装的 183 比较 `PRAGMA table_xinfo`（列名、类型、非空、默认值、主键位）、`index_list` / `index_xinfo`、`foreign_key_list`、触发器。按集合比，不比 `sqlite_master.sql` 文本（`ADD COLUMN` / `DROP COLUMN` 后的建表语句文本必然不同，列序也不同）。另以现有阶梯最低版本（v75）的最小库为起点升级一次再比一次，作为「最老 fixture」的覆盖（阶梯 75 → 182 不是本批改的，只验终点形状）。
3. **回填正确性**：每段一组表驱动的金样用例：种子 → 迁移 → 逐表逐行断言。重点：LWW 平局保留本机、`#ep` 解析、`DateTime` 秒 → 毫秒、解码失败计数而非抛、找不到属主的状态键被删、`fushi-ext:` 无损。
4. **中途崩溃可重入**：`MigrationFaultInjector` 在「段事务提交前」「段提交后、下一段开始前」「D2 某批次中间」各注入一次异常，重开库跑完，最终整库导出与一次跑完的结果逐字节相同；对已完成的库再跑 v183 是空操作。两个进程同时开同一个 182 库（主进程 + `:popup` 场景）：后到的进程要么等到锁、跳过已完成的段，要么得到类型化的「正在升级」失败，不出现未分类的 `SQLITE_BUSY`；最终库与单进程跑完的相同。宿主文件步骤在「复制后 / 库提交后 / 删源前」各杀一次。
5. **备份**：用 fixture 打一个「另一台设备」的旧包（`BackupMeta` 根是别的路径），新版覆盖导入与合并导入后所有受管路径在本机可解析；新版导出包被旧版门拒绝（构造 `schemaVersion = 183` 的元数据走现有校验）。服务端：manifest 2 的包恢复到另一个 `data_dir`。
6. **`PendingSegment` 拦截**：存在未实现段时升级抛 `Batch3IncompleteError` 且库原样。
7. **规模**：合成 5 万视频行、20 万偏好行、2 千来源条目，记录各段耗时写进 PR 描述（不做阈值断言）。
8. **真机**：iOS 模拟器「旧版装好有库 → 覆盖安装新版（换容器 UUID）→ 打开视频 / 有声书 / 漫画」；Android 真机双书库根场景。按 CLAUDE.md 阅读器修复要求，L1 在漫画阅读器上验恢复位置。

测试只定向跑各 PR 新增 / 改动的文件；全量由集成分支合进 `develop` 前跑一次（CLAUDE.md「开 PR 不跑全量，合并时跑一次」）。

## 8. PR 拆分与并行

全部 PR 以 `integration/batch3`（从 `develop` 开）为基；集成分支中途不追 `develop`，开整批 PR 前合一次。

| PR | 内容 | 主要文件范围 | 依赖 | 可开工时刻 |
|---|---|---|---|---|
| **P0 schema 冻结** | v183 分支、段账本与执行器、`PendingSegment`、`DatabaseHostContext` 与全部开库点、`StoredPath` 值类型（纯类型，不接任何列）、本文全部新表 / 新列 / 触发器的 DDL 与 drift 定义、新表的备份去向登记、宿主步骤执行器 | `fushi_core/lib/src/database/{tables.dart,batch3_tables.dart(新),database.dart,database.g.dart,db_schema_version.dart,database_host_context.dart(新),migrations/v183/**(新)}`、`fushi_core/lib/src/storage/stored_path.dart(新)`、`fushi_engine/lib/foundation/host_steps.dart(新)`、所有 `FushiDatabase(...)` 调用点、`fushi/lib/src/sync/backup_service/table_rules.part.dart` | 无 | 立即 |
| **PT 测试框架** | fixture 工具与 v182 fixture、结构等价守卫、故障注入、双进程用例骨架 | `tool/db_fixture/**(新)`、`packages/fushi_core/test/fixtures/**`、`packages/fushi_core/test/migration_v183/**(新)` | P0 的接口（可先按本文接口写，P0 合入后对齐） | 立即 |
| **F5a 版本号按类别** | §3.5 第一步 | `database_prefs_media.part.dart`、各读者 | P0（上下文） | 立即（P0 合入后合） |
| **B5** | §3.12 | `fushi/lib/src/sync/{interconnect_sync_backend.dart,sync_repository.dart,interconnect_host_channel.dart,video_remote_client.dart,remote_book_source_host.dart}`、`profile/profile_repository.dart`、`fushi_engine` 新 `host_identity.dart` | 无 | 立即 |
| **M2a Mihon 偏好** | §3.10 前半 | `mihon_manager.dart`、`mihon_bridge_runtime.dart`、`android/.../MihonPreferenceBridge.kt`、`MihonChannelHandler.kt` | 无 | 立即 |
| **N1** | §3.11 | `fushi/lib/src/media/torrent/**`、`download_actions.dart`、`anime_download_dialog.dart`、`browse_page.dart`、`media_collection_detail_page.dart`、`media_link_opener.dart`、`ctl_anime_download_routes.dart`、`app_model.dart`（装配） | P0（宿主步骤执行器） | 立即 |
| **D2-core** | 清单下沉、`d2/*` 段、列改 `StoredPathConverter`、`RootRegistry`、引擎仓库签名改 `StoredPath` | `fushi_core/lib/src/database/{stored_path_inventory.dart(新),stored_path_roots.dart(新),migrations/v183/d2_*.dart,tables.dart,database.g.dart}`、`fushi_core/lib/src/storage/{root_registry.dart,stored_path_mapper.dart,stored_path_shape.dart}(新)`（`RootRegistry` 在 core，见 §3.1 落地偏离）、引擎各仓库 | P0 | P0 合入后 |
| **I1** | §3.7 | `fushi_core/.../migrations/v183/i1_*.dart`、`packages/fushi_audio/lib/src/audiobook/**`、`audiobook_session_launcher.dart`、`epub_backed_srt_book.dart`、同步 / host 有声书段 | P0 | P0 合入后 |
| **I2** | §3.8 | `migrations/v183/i2_*.dart`、`audiobook_repository.dart`、备份 / 合并 / 同步 / host 里的 `audiobook_*` 前缀、`tables.dart`（删 `follow_audio`） | P0；与 I1 并行（数据不相依），按 `progress_key` 键控（§3.8），不依赖 `AudiobookIdentity` | P0 合入后 |
| **H1** | §3.6 | `migrations/v183/h1_*.dart`、`fushi_engine/lib/media/video/progress/**(新)`、`video_fushi_page.dart`、`web_video_fushi_page.dart`、`video_fushi/web_source.part.dart`、`video_player_controller.dart`、`remote_video_resume.dart`、host 视频段、`sync/`、`tables.dart`（删三列） | P0 | P0 合入后 |
| **L1** | §3.9 | `migrations/v183/l1_*.dart`、`fushi_engine` 新 `manga_progress_store.dart`、`manga_fushi_page.dart`、`interconnect_book_progress_sync.dart`、`interconnect_manga_chapter_sync.dart`、`sync_compare_dialog.dart`、`sync_manager.dart`、`kavita_manga_sync.dart`、`book_continue.dart` | P0 | P0 合入后 |
| **E3** | §3.3 | `migrations/v183/e3_*.dart`、`fushi_engine/lib/media/source_library/**`、`video_library_prune.dart`、`source_library_scanner.dart`、`game_source_scanner.dart`、`music_library_scanner.dart`、服务端 `library_scanner.dart` | P0；回填段在顺序上排在 D2 后，开发可并行（种子直接写 `fushi-src://` 值） | P0 合入后 |
| **E5** | §3.4 | `migrations/v183/e5_*.dart`、`fushi_engine/lib/media/library_enrichment/**(新)`、`home_video_page.dart`、`cover_backfill_ledger.dart`（删）、服务端 `library_scanner.dart` / `server_runtime.dart` | P0；与 E3 在服务端扫描器上有同文件改动，用锁 `b3-server-scanner` 串行落盘 | P0 合入后 |
| **D3** | §3.2 | `migrations/v183/d3_*.dart`、`fushi_core` `ManagedStore`、`fushi_engine` 回收器、`video_storage.dart`、`video_book_repository.dart`、`collection_asset_reclaim.dart`、`epub_storage.dart`、`manga_storage.dart`、`storage_usage_service.dart`、`library_content_audit.dart`、`android_library_db_witness.dart`、`orphan_book_recovery.dart` | P0；运行期用 D2-core 的 `StoredPath` 列类型 | D2-core 合入后（回填段可提前写） |
| **M2b LNReader** | §3.10 后半 | `fushi/lib/src/media/novel/online/**`、`docs/agent/online-sources.md` | P0；§10 Q4 拍板 | 拍板后 |
| **D2-app** | 删 rebasers、读时倒推、散书合并改「搬文件 + 改根」、app 调用点改 `StoredPath`、`d2/layout_app` 步骤 | `fushi/lib/src/storage/**`、`video_resource_check.dart`、app 各写路径处 | D2-core | D2-core 合入后 |
| **D2-backup** | §4.1 | `fushi/lib/src/sync/backup_service.dart`、`backup_service/**`（删 `path_rebase.part.dart`）、`backup_merge_engine.dart`、`ctl_data_wire.dart` | D2-core | D2-core 合入后 |
| **D2-server** | §4.2、§6 | `packages/fushi_server/lib/src/{server_paths.dart,backup/server_backup.dart,server_runtime.dart}`、`docs/agent/server-parity-gaps.md` | D2-core | D2-core 合入后 |
| **收口** | 集成分支上全量 analyze / 测试 / 结构守卫 / 规模测量 / 真机复测，开 `integration/batch3 → develop` 的整批 PR | — | 全部 | 最后 |

并发：第一波 7 个（P0、PT、F5a、B5、M2a、N1，加 M2b 若已拍板）同时开；P0 合入后第二波 7 个（D2-core、I1、I2、H1、L1、E3、E5）同时开；D2-core 合入后第三波 4 个（D3、D2-app、D2-backup、D2-server）。P0 和 D2-core 是仅有的两个串行瓶颈，所以这两个要先派、范围压到最小（P0 不接任何业务逻辑，D2-core 不删 app 层旧机制）。

冲突热点与锁（`<协调目录>/locks/<锁名>`）：

| 热点 | 涉及 PR | 处理 |
|---|---|---|
| `tables.dart` / `database.g.dart` | P0、D2-core、H1、I2 | 生成文件冲突一律在集成分支上重跑 `build_runner`，不手合；锁 `b3-tables` |
| `app_pref_keys.dart`（键族改 `retired`） | F5a、H1、I2、I1、E3 | 锁 `app_pref_keys` |
| `app_model.dart` | N1、E5、D3、M2b | 锁 `app_model` |
| i18n json | 任何加文案的 PR | 只用 `i18n_sync.dart`，锁 `i18n` |
| 服务端 `library_scanner.dart` | E3、E5 | 锁 `b3-server-scanner` |
| `migrations/v183/segments.dart` | 只有 P0 写；各项 PR 只改自己的段文件 | 无冲突 |

每个实现代理开工前在协调目录登记 claim（CLAUDE.md「多 agent 并发」）。

## 9. 风险与回滚

| 风险 | 影响 | 处置 |
|---|---|---|
| 路径落错根 | 该值成为 `fushi-ext:`，同设备照常可用，只是换根后不自动跟随（与现状同） | 改写无损；`detail_json` 记各表落 `fushi-ext:` 的条数，真机复测看计数；`legacyHints` 覆盖 iOS 换 UUID |
| 迁移耗时长 | 首启停在遮罩 | SQL 集合改写、D3 / E3 不碰磁盘；规模测量写进收口 PR |
| `:popup` 与主进程同时升级 | 锁竞争；长段（D2）可能超过 5 s busy 超时 | 段首条语句即拿写锁；后到的进程等不到锁时开库失败为类型化的「主程序正在升级数据」，`:popup` 显示该提示结束本次查词，不在原地重试；双进程用例（§7.4） |
| 半套迁移进入用户库 | 违反「只迁移一次」 | `PendingSegment` 拦截 + 集成分支一次合入 |
| 合入前又发了改 schema 的热修版 | 版本号撞车（BUG-2162 同类） | 本批改用下一个版本号；段 id 与版本号无关，不改段代码 |
| 旧版 app 打开新库 / 导入新包 | 拒绝打开 / 拒绝导入（既有保护） | 回滚办法见下 |
| 进度不再随 Profile（H1） | 用户可见 | §10 Q2 |
| 漫画本地卷改写章状态，推翻 2026-09-12 设计第 8 条「零迁移」 | 已拍板设计变更 | §10 Q1 |
| SQLite 版本不支持 `DROP COLUMN` | 迁移失败 | P0 断言打包的 SQLite ≥ 3.35（app 与服务端都是 `sqlite3` 3.x 包） |
| 服务端词典目录搬迁 | 搬迁中途崩溃 | 宿主步骤的复制 → 提交 → 删源纪律 |

回滚：

- **库**：`restore_points/<id>-fushi-pre_update/fushi.db`（`fromSchema` 182）是 182 形态的事务一致副本。回滚 = 装回 v3.4.2 + 用该文件替换 `fushi.db`（并删 `-wal` / `-shm`）；之后的版本在降级屏上可一键回滚（拍板 `pr4463-chain`）。写进发版说明与 `docs/agent/build.md` 的发版注意事项；不做应用内一键降级（降级后新版写入的数据会丢，必须让用户明确知道）。
- **文件**：LNReader 原文件改名保留；`local_audio` / `window_icon` / 服务端词典目录搬迁在账本 `detail_json` 记源与目标，回滚说明按它反向搬。
- **代码**：集成分支整批合入，整批 revert 即回到 182 代码；已升级到 183 的库只能走上面的快照回滚。

## 10. 待拍板

1. **漫画本地卷的固定章 key 与推翻「零迁移」**：推荐 `kLocalVolumeChapterKey = 'fushi:volume'`（不会与 Mihon 的章 URL、Aidoku 的 key 撞），并接受改掉 2026-09-12 漫画设计第 8 条；单卷的书级 wire 由章状态无损投影，旧对端无感。
2. **视频进度不再随 Profile**：`video_remote_*` 进度键现在随 Profile（`PrefPolicy.profile`，注释说是「按现状默认策略登记」），本地视频的进度在 `video_books` 行上从来不随 Profile，两者本来就不一致。推荐统一为不随 Profile，迁移时把各 Profile 快照里的值按戳合并成一份。
3. **视频逐条播放偏好（调轴 / 音轨 / 副字幕 / 音量 / 倍速）与 `tts_resume_` 等其余状态键族是否本批一起搬表**：推荐不搬，留在偏好表按 `state` 不抬版本号（F5 第一步已消除它们的全局重载代价）；它们要搬就是下一个发版周期的那一次迁移，本批范围已经很大。
4. **LNReader 入库，推翻 `online-sources.md`「不进 Drift」**：推荐入库（方案 A），表名用 `lnreader_*`；M1（Mihon 与 LNReader 共用扩展管理）以后再定是否合表。备选 B 是保留文件、抽通用 `JsonFileStore`，能消掉这一类 bug 但不满足「入库」这一项。
5. **集成分支整批合入 vs 逐个进 `develop`**：推荐集成分支 `integration/batch3`，验完一次合入；逐个进 `develop` 会让 TestFlight 用户的库停在中间形态。
6. **删旧列**（`video_books` 三个进度列、`audiobooks.follow_audio`）：推荐删；留着就是不再更新的第二份「真相」，且会让结构等价守卫的新装库与升级库不一致。
7. **迁移前快照空间不够时**：推荐拒绝升级并提示腾空间（不跳过快照）。代价是极少数磁盘紧张的用户要先清理才能用新版。
8. **E3 缺失策略**：按审计修正版沿用各宿主现有语义（app 视频保留行标 `missing`、服务端按 `pruneMissing`），本批不统一；要统一单独上拍板台。
9. **服务端词典目录统一方向**：推荐服务端搬到 app 的布局（服务端实例少、搬迁可控），而不是动 app 的 `dictionaryResources`。

### 10.1 拍板结果（2026-12-01，集成方按用户授权代拍）

| # | 结果 |
|---|---|
| 1 | 按推荐：`fushi:volume`，推翻「零迁移」 |
| 2 | 按推荐：视频进度统一不随 Profile，迁移按戳合并 |
| 3 | **不按推荐：本批一起搬表**。用户口径「不发版就只有一次迁移」，下一个发版周期不再为这批状态键另开迁移；视频逐条播放偏好与 `tts_resume_` 等状态键族在本批搬进专用表（并入 F5 第二步，单列 PR **F5b**，P0 合入后开工） |
| 4 | 按推荐：方案 A，LNReader 入库，表名 `lnreader_*` |
| 5 | 按推荐：`integration/batch3` 整批合入 |
| 6 | 按推荐：删旧列 |
| 7 | 按推荐：空间不够拒绝升级并提示 |
| 8 | 按推荐：本批沿用各宿主语义（缺失策略已是扫描宿主端口的一项） |
| 9 | 按推荐：服务端搬到 app 布局 |
