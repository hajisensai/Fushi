## BUG-6418 · 启动补建翻阅索引时碰上导入词典，剩下的词典整轮放弃，「正在建立索引…」一直不消失
- **报告**：2026-12-24（自查：试用版启动后马上导入三本 MDX，约 50 本词典的翻阅索引停在没建好）
- **真实性**：✅ 真 bug（根因 `packages/fushi_dictionary/lib/src/engine/fushidicts.dart` 的 `withMappingsReleased`：导入 / 删除期间维护命令直接返回「推迟」，而 `packages/fushi_engine/lib/dictionary/dictionary_startup_backfill.dart` 每步只跑一遍，推迟的那些要等下次启动才再试）
- **[x] ① 已修复** — `FushiDicts.whenMappingsUsable()` 在导入 / 删除全部结束时完成；`runDeferredMaintenance`（`dictionary_startup_backfill.dart:16`）等它完成后接着做被推迟的几本，三步补写（翻阅索引、样式表等）共用
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/dictionary/dictionary_startup_backfill_test.dart`；真原生库的「导入期间推迟、结束后可用」在 `packages/fushi_dictionary/test/headword_browse_native_test.dart`
- **备注**：
