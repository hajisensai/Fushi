## BUG-5931 · 导入已删除 Anki 卡的 revlog：挂靠卡 ID 验不上别名，那一段每次收尾整表重算
- **报告**：2026-12-02（BUG-5768 按类盘点时发现的同类问题）
- **真实性**：✅ 真 bug，Rust 层复现：只含已删除卡 revlog 的一批 `import_drafts`，`settled.aliasRebuilds == 1`（别名表整表
  重算）。
  - 根因：来源包里卡已删、revlog 还在的复习（BUG-4657）挂在 `deleted_anki_card(默认牌组, 来源卡 id)` 上
    （`packages/fushi_engine/lib/srs/apkg/srs_apkg_import.dart:1665`，规则 `native/fushi_fsrs/src/gen4_ids/rules.rs:129`）。
    来源卡 id 不在任何操作里，别名层验不了这张卡（规则注释原话「来源卡 id 不在任何操作里，别名层验不了它」）。这张卡是
    这一批的新卡、又是非随机 ID，增量证明条件 b（`native/fushi_fsrs/src/store/gen4/alias.rs` `alias_probe`）不成立，
    退回整表重算——与 BUG-5768 同一个机制：派生 ID 的公式输入不在证据里。
  - 触发面：带学习进度导入、来源包里有已删除卡的 revlog。只在导入末尾 `_importDeletedCardRevlogs` 那一段，按每 1000 条
    日志一块收尾，开销是「块数 × 库大小」。
- **[x] ① 已修复**（提交 `597bf849ba`）— 与 BUG-5768 同一条通道：这些日志在 JSON 顶层带 `ankiDeletedCard: <来源卡 id>`（Dart
  `srsAnkiDeletedCardKey`，`_revlogLog` 的 `deletedAnkiCard`，`srs_apkg_import.dart:1698`），落在 `Log4.extra`，不改操作体
  格式。内核 `anki_import_rules::deleted_card_origin` 读进别名证据（`LogEv.deleted_anki_card`），`gen4_ids/alias.rs`
  新增 `deleted_cards`（在 `derived_logs` 之前，`alias.rs:1229`）：卡 ID 确实是「规范默认牌组或它某个带盐别名 + 来源卡
  id」按公式派生的，就按规范默认牌组派生；挂在它上面的导入日志随卡的规范 ID 派生。值不可信：算不出这张卡的照旧验不上。
  已有的库里没有带这个键的日志，别名表与整表重算的结果不变，不需要迁移。
- **[x] ② 已加自动化测试** — Rust `store/gen4/cmd/writes_tests.rs`
  `importing_deleted_card_revlogs_keeps_the_alias_table_incremental`（三批删卡 revlog，每批 `aliasRebuilds == 0`、末尾与
  从头重建逐字相同；修复前第一批就是 1）、`gen4_ids/tests.rs`
  `a_deleted_anki_card_named_by_its_logs_derives_from_the_default_deck`（规范 / 带盐默认牌组都验上并归到规范卡，日志随卡
  派生；不带 / 伪造的验不上）、`anki_import_rules.rs` `deleted_card_origin_reads_only_an_integer`；Dart
  `srs_apkg_deleted_card_revlog_test.dart` 断言删卡复习的日志带来源卡 id、活卡的不带。
- **备注**：手头的真实大包没有已删除卡的 revlog，没有整包实测；修复前后的差别由 Rust 层的整表重算次数钉住。
