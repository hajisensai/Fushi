## BUG-6306 · 按单词清除查词记录：写法和记录不逐字相同就一条都清不掉
- **报告**：2026-12-22（#5376 审查登记，报告里编号 6261）
- **真实性**：✅ 真 bug。`native/fushi_fsrs/src/store/gen4/cmd/lookups.rs` 的 `purge` 用 SQL 的 `hw=?4` 逐字比词头，输入只查了非空。多一个空格、全角半角或大小写不同、平假名片假名不同，都回 `clearedLookups: 0`，用户以为没有记录，记录其实还在。
- **[x] ① 已修复** — 按折叠后的词键比（`card_cache::fold_word_key`，与 Dart 侧 `srsDonationWordKeyFold` 同一口径：去空白、全角 ASCII 转半角、片假名转平假名、小写），未选候选同样折叠；折叠后为空的输入拒绝。候选 JSON 读坏时报错，不当成没命中。
- **[x] ② 已加自动化测试** — `lookups_tests.rs` 的 `lookup_purge_by_word_uses_folded_word_key`、`card_cache.rs` 的 `fold_word_key_matches_donation_folding`。
- **备注**：取自 PR #5421。折叠没有索引可用，要过一遍全部查词：50 万条（三分之一带 4 个候选）、`quick` 构建实测约 0.47 秒，改前的 SQL 逐字匹配同样是全表扫，约 0.33 秒（`lookup_purge_by_word_scale`，默认不跑）。
