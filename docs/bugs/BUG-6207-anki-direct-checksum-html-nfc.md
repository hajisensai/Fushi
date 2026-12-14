## BUG-6207 · 并行版查重校验和未剥 HTML / 未做 NFC，带 HTML 或分解形假名的词查不出重复
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/src/main/java/app/fushi/reader/DirectAnkiProvider.java:367`（develop）`fieldChecksum` 直接对原文取 SHA-1；Anki 的 csum 是剥 HTML / 媒体标签、解实体后算的，首字段带 HTML 的笔记永远查不中；读音过滤也没做 NFC）
- **[x] ① 已修复** — 与 libanki `field_checksum` 同口径（NFC → 媒体标签换文件名 → 剥注释 / style / script / 标签 → 解实体 → SHA-1 前 8 hex）；读音按 NFC 比较。沿用原 PR 4650cbb4d4
- **[x] ② 已加自动化测试** — `fushi/test/android/direct_anki_provider_contract_test.dart` 场景 `checksum-and-duplicate-match-nfc-html-img-entities`；`fushi/test/android/anki_kuma3_handler_contract_test.dart` 场景 `nfc-reading-filter-and-incomplete-model-retry`
- **备注**：无
