## BUG-5717 · v117 之前的库升级时被凭空建出协议 1 的 SRS 表，SRS 存储随即被「先用旧版本搬迁」挡住
- **报告**：2026-12-01（第 3 批 PT 结构等价守卫发现：v2.7.0 发版 fixture 升级到当前 schema 后比新装库多 9 张 `srs_*` 表）
- **真实性**：✅ 真 bug。
  - 根因 `packages/fushi_core/lib/src/database/database.dart:3000`：迁移阶梯 `from < 117` 一步无条件 `_createLegacySrsTables(kLegacySrsV117Tables)`。这一步当年是给 Dart 版 SRS（表在主库里）建表；2026-10-23 起 SRS 归 Rust 的 `srs.db`，G7-6 又删掉了「协议 1 表 → srs.db」的搬迁入口。v117 之前的库**从来没有 SRS 数据**，现在仍被建出 9 张空的老形态表。
  - 后果 `packages/fushi_engine/lib/srs/srs_storage.dart:102-117` `srsLegacyMainDatabasePending`：主库里有 `srs_entities`、目录里没有 `srs.db` / `srs4.db` 就判「有没搬的旧数据」，`SrsStorage.open` 抛 `SrsLegacyMainDatabasePending`，app 提示「先用旧版本打开一次完成搬迁」。从 v2.x（schema < 117）直接升到当前版本的用户：SRS 打不开，提示的操作对他们毫无意义（没有任何数据要搬）。
  - 复现：`packages/fushi_core/test/migration_v183/schema_equivalence_test.dart` 的 v2.7.0 用例（v104 → 当前）——升级库多出 `srs_cards_cache` / `srs_entities` / `srs_event_local` / `srs_field_edits` / `srs_local_state` / `srs_notes_cache` / `srs_review_logs` / `srs_sent_batches` / `srs_unknown_events`。
- **[ ] ① 未修复** — 根本方案（两处，缺一不可）：
  1. 阶梯不再为 v117 之前的库建老形态 SRS 表：删 `database.dart:3000-3001` 的 `_createLegacySrsTables(kLegacySrsV117Tables)` / `_ensureSrsIndexes()` 与随之无人引用的 `kLegacySrsV117Tables`；`fushi/test/database/migration_v117_srs_tables_test.dart` 改为断言「v116 库升级后没有 `srs_*` 表」。
  2. 已经被建出空表的库（已从 v2.x 升到 3.4.x 的用户）：`srsLegacyMainDatabasePending` 的判据从「表在」改成「表里有数据」——四张数据表（`srs_entities` / `srs_field_edits` / `srs_review_logs` / `srs_unknown_events`）全空时这些表只是结构残留，删掉 9 张表并照常打开；有数据才拒绝。`packages/fushi_engine/test/srs/srs_legacy_main_database_test.dart` 加「空的老形态表：删表、照常打开」。
  这是 75 → 182 阶梯与 SRS 存储的问题，不在第 3 批（v182 → v183）的改动范围内，单独修；修好后删掉结构等价守卫里的 `kKnownLadderResidue` 豁免（豁免是双向的：残留不再出现时守卫会红，提醒删豁免）。
- **[ ] ② 未加自动化测试** — 守卫已能复现（见上）；修复时补上述两条定向测试。
- **备注**：第 3 批 PT 流（arch/b3-pt-fixtures）2026-12-01 登记。
