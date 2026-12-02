## BUG-5790 · old-ladder-migration-tests-cannot-cross-v183
- **报告**：2026-12-02（第 3 批 H1 复审修复时定向跑测试发现，集成方转交）
- **真实性**：✅ 真（测试夹具类缺陷，非生产路径）。`fushi/test/database/migration_v8x / v9x_*_test.dart` 这批旧版本阶梯测试有两种造库办法，都走不过 v183：
  1. 手写一份早期版本的局部 schema（如 `migration_v85_video_last_played_at_test.dart` 只建 `video_books` / `video_watch_statistics`）：整条阶梯跑到 v183 的 `s01/ddl` 时 `ALTER TABLE media_sources ADD COLUMN last_scan_id` 报 `no such table: media_sources`（`packages/fushi_core/lib/src/database/migrations/v183/s01_ddl.dart` `runS01Ddl` 的 `addColumn`）。
  2. 「建当前库 → DROP 掉几列 → `user_version` 写回旧号」（`migration_v88_content_language_rest_test.dart` `seedV87`、`migration_v97_schema_drift_repair_test.dart`、`migration_v98_video_grouping_test.dart`）：库里已经带着第 3 批的表 / 列 / 视图，阶梯到 v183 时 `addColumn` 撞重复列；H1 之后更早一步，`DROP COLUMN` 就因视图 `video_book_entries` 引用该列而失败。
  根因是同一个：v183 只支持「真实 v182 形状」这一跳（设计 `docs/specs/2026-12-01-batch3-single-migration.md` 只考虑 v182 → v183），而这些测试用的是假造形状、又整条阶梯走到当前版本。
- **[ ] ① 未修复** — 根本方案待 P0 / 集成方定：旧版本阶梯测试只验到它所守的那一版（或改用 PR-T 的真实发版 fixture 起步），不再整条走到 v183；或者整批退役（v183 起只认 v182 起点）。H1 不在自己的 PR 里单改这几条夹具，避免与 P0 的处置分叉。
- **[ ] ② 未加自动化测试** — 处置定下后由该处置自身的测试覆盖。
- **备注**：受影响用例（2026-12-02 在 arch/b3-h1-video-progress 上实跑）：`migration_v85_video_last_played_at_test.dart` 5 条、`migration_v86_secondary_subtitle_delay_test.dart` 3 条、`migration_v88_content_language_rest_test.dart` 4 条、`migration_v97_schema_drift_repair_test.dart` 2 条、`migration_v98_video_grouping_test.dart` 1 条。integration/batch3 尖端（无 H1）上第 2 类同样红（撞重复列），只是报错语句不同。
