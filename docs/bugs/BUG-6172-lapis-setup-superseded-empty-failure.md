## BUG-6172 · 刷新或切换应用顶掉在途的建 Lapis 后弹出空原因的失败提示
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/anki/anki_view_model.dart:147`、`:362`（develop）：`fetchConfiguration` / `createLapisSetup` 没有代次，晚到的旧结果会覆盖新状态；原 PR 加了代次但被顶掉时返回无 message 的 `failed`，UI 弹「创建失败：」空原因；设置页还在途时直接吞掉用户改选的「Anki 应用」）
- **[x] ① 已修复** — `LapisSetupOutcome.superseded` 成为独立结局（含旧调用随后抛错的情况），`showLapisSetupResult` 不弹提示、`promptCreateLapisIfCannotMine` 不算成功、CLI 操作回独立文案；设置页「Anki 应用」在途时照样接受选择，由 `chooseAnkiDroidApp` 顶掉在途的那次
- **[x] ② 已加自动化测试** — `fushi/test/anki/anki_view_model_supersede_test.dart`
- **备注**：无
