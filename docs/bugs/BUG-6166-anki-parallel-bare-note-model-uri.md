## BUG-6166 · 并行版 / kuma3 读写笔记字段与笔记类型时落到官方主包 provider
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/src/main/java/app/fushi/reader/AnkiChannelHandler.java:927-930`（develop）`modelIdForNote` 用裸 `FlashCardsContract.Note.CONTENT_URI`，`:1198` `noteTypeUri` 用裸 `Model.CONTENT_URI`——都是写死的主包 authority。并行版 / kuma3 上 notesInfo / 覆盖字段 / Lapis 样式读写查的是官方 AnkiDroid，同时装两份时会读写另一份收藏）
- **[x] ① 已修复** — flashcards provider URI 一律经 `AnkiUris`（按解析出的 `AnkiDroidTarget` 重挂 authority）构造；handler 每次调用只解析一次目标并显式传给各操作，提交 fdf1891735b（URI 收口沿用原 PR 4650cbb4d4）
- **[x] ② 已加自动化测试** — `fushi/test/android/anki_kuma3_handler_contract_test.dart` 场景 `dual-db-same-id-kuma3-zero-official-hits` / `dual-db-same-id-anki-debug-zero-official-hits`（两份收藏同 ID，所有读写对官方 provider 0 次访问）；`fushi/test/android/ankidroid_parallel_build_guard_test.dart` 禁裸 `FlashCardsContract.*.CONTENT_*URI` 守卫
- **备注**：真机双装复测待补。
