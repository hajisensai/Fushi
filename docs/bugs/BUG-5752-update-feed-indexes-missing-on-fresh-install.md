## BUG-5752 · 新装库没有 `update_feed_entries` 的两条索引，只有从 v102 之前升级上来的库才有
- **报告**：2026-12-02（第 3 批 PT 结构等价守卫发现：v2.2.4（schema 94）发版 fixture 升级到当前 schema 后比新装库多两条索引）
- **真实性**：✅ 真 bug。
  - 根因 `packages/fushi_core/lib/src/database/database.dart:2602-2609`：v102 步在升级路径上内联 `CREATE INDEX IF NOT EXISTS idx_update_feed_kind_seen ON update_feed_entries (kind, seen_at)` 与 `idx_update_feed_discovered ON update_feed_entries (discovered_at)`，而表声明 `packages/fushi_core/lib/src/database/tables.dart:3839` 起的 `UpdateFeedEntries` 没有对应的 `@TableIndex`，`_ensureIndexes` 也不建它们——新装库（`onCreate` 的 `createAll`）从来没有这两条索引。
  - 后果：同一个 schema 版本有两种形状。v102 之前装的用户有索引；v2.7.0 起新装的用户没有，「未读计数 / 按域分组」（按 `kind, seen_at`）与列表倒序（按 `discovered_at`）在他们那里走全表扫描。代码与测试只按新装库的形状写，看不到这个分叉。
  - 复现：`packages/fushi_core/test/migration_v183/schema_equivalence_test.dart` 的 v2.2.4 用例（94 → 当前）报 `table update_feed_entries index idx_update_feed_discovered / idx_update_feed_kind_seen: 新装库没有，升级库多出来`；v2.7.0（104，新装于 v102 之后）与 v3.4.2（182）用例没有这两条，说明新装库确实缺。
- **[ ] ① 未修复** — 根本方案：索引是要的（v102 步的注释写明这是仅有的两种读法），所以让**声明**成为唯一来源：`UpdateFeedEntries` 加两条 `@TableIndex`（同名同列），重跑 build_runner，新装库由 `createAll` 建；v102—v182 新装的库由 v183 的 DDL 段补建（P0 `s01/ddl` 按 drift 生成的具名 Index 访问器建索引；它若只建本批新表的索引，就在该段把这两条一并 `CREATE INDEX IF NOT EXISTS`）。改 `tables.dart` 属第 3 批 schema 热点（P0 持锁），由 P0 / 集成方在 v183 里做；做完删掉结构等价守卫里 `kKnownLadderResidue` 的 v94 索引豁免（豁免是双向的：残留不再出现时守卫会红）。
- **[ ] ② 未加自动化测试** — 结构等价守卫已能复现（见上），修好后豁免一删即为回归测试。
- **备注**：第 3 批 PT 流（arch/b3-pt-fixtures）2026-12-02 登记。同类排查：守卫比的是全部表 / 列 / 索引 / 触发器 / 视图，v94、v104、v182 三个 fixture 升级后的差异只有这两条索引与 BUG-5717 的 SRS 空表，没有别的「只在升级路径上建」的结构。
