## BUG-6234 · 多条每日复习上限并存时到期一格误显示剩余分钟
- **报告**：2026-12-17（用户：合并 PR #5312「多条每日复习上限」后的审查跟进）
- **真实性**：✅ 真 bug。根因 `native/fushi_fsrs/src/store/study.rs`（旧 `count_tree` 折叠各条上限处，约 1154 行）：
  复习额度 `room` 取各条上限的最小值，剩余分钟却是 `minutes.or_else(|| unit.minutes_left(..))`——只要挂了分钟上限且没用满
  就是 `Some(N)`，不管有没有更紧的次数 / 卡片数上限。界面（`fushi/lib/src/pages/implementations/srs/srs_ui.dart`
  `SrsReviewCell.byMinutes`、`srs_deck_home.dart` `_srsDeckMeta`、Apple 牌组树）的前提是「分钟非空 ⇒ 到期数是没截的
  全部到期卡」，多条上限时这个前提不成立：卡片上限只剩 1 张、分钟还剩 30 分钟，到期一格写「30 分钟」，实际只出 1 张。
- **[x] ① 已修复** — 内核新增 `review_room_and_minutes`（`study.rs`）：剩余分钟只在分钟上限决定这一层到期数时给出
  （单看分钟上限截出的到期数 = 所有上限一起截出的到期数；分钟用满时必为决定者，给 0），否则 None；界面仍只看
  `reviewMinutesLeft` 是否为 null，判定只在 Rust 做一次。`_srsDeckMeta` 改走 `SrsReviewCell.byMinutes` 同一判定。
  顺手把设置页「单位 · 复习上限偏低」提示的两段拼接换成带参数的 `srs_settings_review_limit_low_scoped`。
- **[x] ② 已加自动化测试** — Rust：`store::study::tests::minutes_left_only_when_minute_limit_binds`（各组合）、
  `review_limit_units_count_answers_cards_or_minutes`（真库：卡片上限更紧 → null；次数 / 卡片宽过到期数 → 剩余分钟）；
  Dart：`fushi/test/srs/srs_limit_unit_notice_test.dart`「多条上限：卡片上限更紧时显示张数，分钟上限决定时显示剩余分钟」
  （真内核 → `SrsDeckSummary` → `SrsReviewCell`）。
- **备注**：并列（次数上限剩的正好等于到期数）按分钟显示；到期 0 时界面照旧显示 0。
