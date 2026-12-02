## BUG-5722 · 同步 / DAO 的 LWW 落地处仍有裸比较时间戳的实例，且没有机制阻止再写出来
- **报告**：2026-12-01（架构重构 B7 复审，PR #4747）
- **真实性**：✅ 真缺口。BUG-3367 / BUG-5612 的毒戳纪律（`packages/fushi_core/lib/src/database/sync_stamp.dart`：`syncStampNewer` / `compareSyncStamps` / `capFutureSyncStamp` / `mergeSyncClockStamps`）只有调用方记得用才生效。B7 返修把清单类落地原语（标签时钟、私密 / NSFW / 上锁时钟、解锁口令、合集手动序与多份折叠、作品图谱）、书 CSS、漫画覆写、网页书签整族、在线源条目、视频播放偏好、有声书调轴推拉（BUG-5716）改成原语自己持有纪律；以下仍裸比较（2026-12-01 盘点）：
  - 网页历史：`packages/fushi_engine/lib/sync/aggregate_web_browser.dart:49`（`mergeWebHistory` 的 lastVisitedAt）、`isWebHistorySuppressed`、`packages/fushi_core/lib/src/database/database_web_browser.part.dart:94` / `:197`；
  - 删除墓碑：`packages/fushi_engine/lib/sync/deletion_tombstone_bundle.dart:137`、`deletion_propagation.dart:140`、`packages/fushi_core/lib/src/database/database_library.part.dart:1063`、`packages/fushi_engine/lib/sync/aggregate_sync_service.dart:1918` / `:2068`；
  - 收藏墓碑（与上一条同族）：`packages/fushi_engine/lib/sync/aggregate_sync_service.dart:1222`（`_mergeTombstoneMap` 的并集 `t.deletedAt > prev`）、`:1240-1250`（`_arbitrateFavorites` 的「删除 vs 重收藏」仲裁：`latestCreated` 取大、`deletedAt <= createdAt`、`latestCreated < deletedAt`）、`:1889`（墓碑落地 `t.deletedAt > existing`）；
  - 合集成员墓碑合并：`packages/fushi_engine/lib/sync/collection_sync_engine.dart:583`（`_mergeTomb` 的 removedAt）及折叠里的 publishedAt / lastWrittenAt；
  - 视频元数据作品：`packages/fushi_engine/lib/sync/video_metadata_work_target.dart:150`；
  - 在线源条目 / 流媒体视频的「删除 vs 加入」：`fushi/lib/src/sync/online_library_items.dart:249`、`fushi/lib/src/sync/sync_orchestrator/stream_videos.part.dart:186`；
  - 外部阅读器导入：`fushi/lib/src/sync/external_reader_import/external_reader_import_service.dart:332` / `:412`、`hoshi_stat_segments.dart:166`（单向导入，影响较小，一起收）。
  （「备份合并引擎不碰内核表」原是 `fushi/test/sync/backup_merge_kernel_test.dart` 里读源码文本的守卫，挡不住 `+` 拼接、插值表名、别名变量；B7 第 2 次返修换成 fushi_lints 规则按写法追，2026-12-02 收口时改成结构：引擎只拿门面 `fushi/lib/src/sync/backup_merge_target.dart`（`BackupMergeTarget` / `BackupMergeSource`），内核表只经门面上的落地函数写，规则 `fushi_backup_merge_database_handle` 守引擎里没有数据库句柄、引擎只 import 白名单里点名的库与符号（PR #4747 复审补上：内部持库的全局入口 / 包装层在 import 这一步红）。本条不再管它。）
- **[ ] ① 未修复** — **拍板（用户授权集成方 2026-12-02 代拍）：选 (a)**，在紧随 PR #4747 的独立 PR 里做完并关闭本条（实例横跨 fushi_engine / fushi_core / fushi 三个包约 20 处 wire / DB 边界，单独一批做、单独验证）。原两个候选：(a) 把同步戳做成值类型（`extension type SyncStamp(int)`，只暴露 `compareTo` / `newerThan`（内部走 `compareSyncStamps`）与 `landed()`，不暴露 `>` / `>=`），wire / DB 编解码处转换，裸比较写不出来；(b) fushi_lints 加规则：作用域 `packages/fushi_engine/lib/sync/`、`packages/fushi_core/lib/src/database/`、`fushi/lib/src/sync/`，两侧都是 `int` 且至少一侧是 `*At` 字段 / 变量的关系比较报红，存量按文件登记账本后逐个迁走。
- **[ ] ② 未加自动化测试** — 随①：每个迁走的实例补「对端毒戳 / 本机已存毒戳」两例（参照 `fushi/test/sync/manifest_primitive_poison_stamp_test.dart`）。
- **备注**：B7 已修的实例见 PR #4747；本条只管剩下的与机制。
