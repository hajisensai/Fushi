## BUG-5801 · v85 迁移测试按局部 v84 形状建库，走到 v183 S01 时 ALTER media_sources 报 no such table
- **报告**：2026-12-02（第 3 批 D2-core 定向测试时发现，非用户报告）
- **真实性**：✅ 真红（测试侧夹具与 v183 契约不符），不是生产路径。`fushi/test/database/migration_v85_video_last_played_at_test.dart` 的 `_seedV84` 只建 `video_books` / `video_watch_statistics` 两张表、`user_version` 设 84，开库后迁移链一路跑到 v183；`packages/fushi_core/lib/src/database/migrations/v183/s01_ddl.dart:60` `m.addColumn(db.mediaSources, …)` 假定库是完整的 v182 形状，局部库里没有 `media_sources` → `SqliteException: no such table`。`s01_ddl.dart` / `runner.dart` 在 `integration/batch3` 上就是这样（D2-core 没改），所以基线上同样红。
- **[x] ① 已修复** — 按拍板 utu6rC3BIP 采用完整夹具。复用 `packages/fushi_core/test/fixtures/v182_release.sql` 的全套 DDL，统一在 `test/support/legacy_ladder_fixture.dart` 建空库，再只回退各台阶验证的形状与版本号。重跑幂等的中间库最多升至 v182，避免把已执行 v183 的库再次降号。保留 BUG-5790 的单步验证和完整 v75 真实起点，生产迁移不变。
- **[x] ② 已加自动化测试** — v85 从 v182 发版形状移除 last_played_at 后将版本写回 84，完整升级后从 video_book_entries 核验回填时刻与原进度。单步断言同时保留。
