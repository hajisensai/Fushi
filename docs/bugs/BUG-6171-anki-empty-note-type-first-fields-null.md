## BUG-6171 · kuma3 空笔记类型刷新离线已制卡缓存报查询失败
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/src/main/java/app/fushi/reader/AnkiChannelHandler.java:1087`（develop）`listFirstFields` 走 `/notes` + `mid:<id>`；CardContentProvider 在 `/notes` 一条都没命中时回 null cursor，空笔记类型被当成查询失败）
- **[x] ① 已修复** — provider 声明 spec ≥ 2 时走 `/notes_v2` 参数化查询（空集是 0 行 cursor），旧 provider 保留 `/notes`。沿用原 PR 4650cbb4d4
- **[x] ② 已加自动化测试** — `fushi/test/android/anki_kuma3_handler_contract_test.dart` 场景 `empty-note-type-list-first-fields-spec2-and-spec1`
- **备注**：无
