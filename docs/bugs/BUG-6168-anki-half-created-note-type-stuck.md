## BUG-6168 · 笔记类型模板写入失败后重试报已存在、卡片模板为空
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/src/main/java/app/fushi/reader/DirectAnkiProvider.java:196`（develop）建笔记类型分两步，模板写入的返回值被丢弃；失败时留下只有 provider 占位模板的模型，`AnkiChannelHandler.createNoteType` 再按名字 + 字段数判「已存在」直接返回）
- **[x] ① 已修复** — `DirectAnkiProvider` 模板写入失败照抛；`createNoteType` 遇到同名模型时回读 AnkiDroid 里的模板，第 0 张仍是 provider 插入模型时的占位（`{{第一字段}}` / `{{FrontSide}}…{{第二字段}}`）才补写，用户改过的模板不动。以 AnkiDroid 真实状态为准，不靠进程内记忆（原 PR 的内存 Set 在重启后失效），提交 fdf1891735b
- **[x] ② 已加自动化测试** — `fushi/test/android/anki_kuma3_handler_contract_test.dart` 场景 `nfc-reading-filter-and-incomplete-model-retry`（重试用新 handler 模拟进程重启）；`fushi/test/android/direct_anki_provider_contract_test.dart` 场景 `create-model-throws-when-template-update-returns-zero`
- **备注**：无
