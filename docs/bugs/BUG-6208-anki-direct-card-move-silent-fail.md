## BUG-6208 · 并行版加卡后移卡到目标牌组失败被静默吞掉
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/src/main/java/app/fushi/reader/DirectAnkiProvider.java:229-243`（develop）`moveNoteCardsToDeck` 丢弃每张卡的 update 返回值、查不到卡时返回 false 让 addNote 回 null，笔记其实已落库却报「没加上」，或卡留在默认牌组却报成功）
- **[x] ① 已修复** — 移卡任一步失败 / 一张卡都没有时显式抛带 noteId 的 IllegalStateException；handler 保留 collection-unavailable 分类。沿用原 PR 4650cbb4d4
- **[x] ② 已加自动化测试** — `fushi/test/android/direct_anki_provider_contract_test.dart` 场景 `add-note-throws-with-note-id-when-card-move-fails`、`add-note-files-every-card-on-anki-debug`
- **备注**：无
