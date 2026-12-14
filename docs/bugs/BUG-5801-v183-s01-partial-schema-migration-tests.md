## BUG-5801 · v85 迁移测试按局部 v84 形状建库，走到 v183 S01 时 ALTER media_sources 报 no such table
- **报告**：2026-12-02（第 3 批 D2-core 定向测试时发现，非用户报告）
- **真实性**：✅ 真红（测试侧夹具与 v183 契约不符），不是生产路径。`fushi/test/database/migration_v85_video_last_played_at_test.dart` 的 `_seedV84` 只建 `video_books` / `video_watch_statistics` 两张表、`user_version` 设 84，开库后迁移链一路跑到 v183；`packages/fushi_core/lib/src/database/migrations/v183/s01_ddl.dart:60` `m.addColumn(db.mediaSources, …)` 假定库是完整的 v182 形状，局部库里没有 `media_sources` → `SqliteException: no such table`。`s01_ddl.dart` / `runner.dart` 在 `integration/batch3` 上就是这样（D2-core 没改），所以基线上同样红。
- **[ ] ① 未修复** — 两条路要拍板：(a) v183 只保 v182→v183（第 3 批设计），老版本迁移测试改成「先建完整 v182 库再降版本号」的夹具（同 `migration_v95_video_file_specs_test.dart` 的 `seedV94` 做法）；(b) 删掉 v183 之前那些按局部形状建库的迁移测试。不在 S01 里加 `IF EXISTS` 兜底（那是为测试夹具放宽生产迁移）。
- **[ ] ② 未加自动化测试** — 修复后本文件即回归测试。
- **备注**：同类可能还有别的 `migration_v<N>_*_test.dart` 局部建库夹具，修时一次盘点。
