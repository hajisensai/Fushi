## BUG-5793 · v183-s01-ddl-breaks-minimal-ladder-fixtures
- **报告**：2026-12-02（第 3 批 F5b 实现方跑定向测试时发现）
- **真实性**：✅ 测试红，三条用例都红，换一台机器重跑也一样。`fushi/test/database/migration_v86_secondary_subtitle_delay_test.dart` 手搭了一个 v85 库，只有 `video_books` / `media_collections` 两张表，升到当前版本时在 v183 `s01/ddl` 的 `m.addColumn(db.mediaSources, db.mediaSources.lastScanId)` 处抛 `no such table: media_sources`（`packages/fushi_core/lib/src/database/migrations/v183/s01_ddl.dart:60`；同段 `:61-63` 对 `audiobooks` / `srt_books` 的 `addColumn` 也是无条件执行）。这个夹具在本 PR 只改了断言，没改形状；上述几行出自 P0（`b2b87c7459`），`integration/batch3` 上应当同样红。v183 之前的迁移梯子约定是「表不存在就跳过」（例如 v181 清悬空链接只在表存在时做，BUG-5457），s01 打破了这个约定。真实用户库里这几张表都在，所以这是测试夹具与迁移约定之间的冲突，不影响用户。
- **[ ] ① 未修复** — 两种修法二选一，由 P0 / 集成方定：一是 s01 对旧库可能缺的表加列前先判表是否存在，与梯子约定一致；二是把这类手搭的最小夹具改为「先建全量 schema 再压低 `user_version`」，写法照 `migration_v100_language_profiles_test.dart`。F5b PR 不碰 s01，没修。
- **[ ] ② 未加自动化测试** — 修复时让 `migration_v86_secondary_subtitle_delay_test.dart` 变绿。如果走第一种修法，再补一条「只有部分表的旧库也能升到 v183」的 s01 用例。
- **备注**：发现于 PR #4805（`arch/b3-f5b-state-tables`）的定向测试，dist 运行 `20261202-152017-5c67`。
