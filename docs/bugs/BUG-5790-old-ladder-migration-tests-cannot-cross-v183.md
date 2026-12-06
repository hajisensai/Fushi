## BUG-5790 · old-ladder-migration-tests-cannot-cross-v183
- **报告**：2026-12-02（第 3 批 H1 复审修复时定向跑测试发现，集成方转交）
- **真实性**：✅ 真（测试夹具类缺陷，非生产路径）。`fushi/test/database/migration_v8x / v9x_*_test.dart` 这批旧版本阶梯测试有两种造库办法，都走不过 v183：
  1. 手写一份早期版本的局部 schema（如 `migration_v85_video_last_played_at_test.dart` 只建 `video_books` / `video_watch_statistics`）：整条阶梯跑到 v183 的 `s01/ddl` 时 `ALTER TABLE media_sources ADD COLUMN last_scan_id` 报 `no such table: media_sources`（`packages/fushi_core/lib/src/database/migrations/v183/s01_ddl.dart` `runS01Ddl` 的 `addColumn`）。
  2. 「建当前库 → DROP 掉几列 → `user_version` 写回旧号」（`migration_v88_content_language_rest_test.dart` `seedV87`、`migration_v97_schema_drift_repair_test.dart`、`migration_v98_video_grouping_test.dart`）：库里已经带着第 3 批的表 / 列 / 视图，阶梯到 v183 时 `addColumn` 撞重复列；H1 之后更早一步，`DROP COLUMN` 就因视图 `video_book_entries` 引用该列而失败。
  根因是同一个：v183 只支持「真实 v182 形状」这一跳（设计 `docs/specs/2026-12-01-batch3-single-migration.md` 只考虑 v182 → v183），而这些测试用的是假造形状、又整条阶梯走到当前版本。
- **[x] ① 已修复**（2026-12-04，第 3 批收口 A_db 组）— 根本方案：测试专用的「阶梯只跑到指定版」。
  - `DatabaseHostContext.forTests(migrateToVersion: N)`（`packages/fushi_core/lib/src/database/database_host_context.dart`，生产构造器恒 null）；`FushiDatabase.schemaVersion` 取它（越界抛 `ContractError`）。
  - `onUpgrade` 里每个台阶头从 `if (from < N)` 改成 `if (due(N))`（`due = from < N && N <= to`，`packages/fushi_core/lib/src/database/database.dart` onUpgrade 开头）；目标版不是当前版时，阶梯收尾的 `_createDeclaredIndexes` 与 `beforeOpen` 里按当前形状的对账 / profiles 修复 / 绑根都不做，`onCreate` 拒绝（新建库不能标旧版号）。
  - 夹具：`packages/fushi_core/test/support/legacy_ladder_fixture.dart` 的 `ladderTo(N)` 与 `forgeLegacyVersion`（按当前 schema 建库再退回去时先摘全部视图 / 触发器——v183 之前的库一个都没有，留着会挡 `DROP COLUMN`）。
  - 受影响的阶梯测试（v78 / 79 / 80 / 82 / 83 / 84 / 85 / 86 / 88 / 90 / 97 / 98 / 118 / 124）一律只升到被测那一版，断言按那一版的形状用原始 SQL 读；v124 的旧数据保留裸路径串（真实 v123 形态）。旧备份恢复夹具（`fushi/test/sync/backup_restore_legacy_galgame_text_lines_test.dart`）改由真实 v182 发版夹具建。
- **[x] ② 已加自动化测试** — `fushi/test/database/schema_doc_version_matches_migration_guard_test.dart`「迁移台阶一律写成 due(N)」：onUpgrade 里再出现裸 `if (from < N` 台阶头就红（那种台阶不看目标版，阶梯测试会再走进 v183）。
- **备注**：受影响用例（2026-12-02 在 arch/b3-h1-video-progress 上实跑）：`migration_v85_video_last_played_at_test.dart` 5 条、`migration_v86_secondary_subtitle_delay_test.dart` 3 条、`migration_v88_content_language_rest_test.dart` 4 条、`migration_v97_schema_drift_repair_test.dart` 2 条、`migration_v98_video_grouping_test.dart` 1 条。integration/batch3 尖端（无 H1）上第 2 类同样红（撞重复列），只是报错语句不同。
