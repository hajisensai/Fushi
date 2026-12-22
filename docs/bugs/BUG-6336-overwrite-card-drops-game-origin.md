## BUG-6336 · 覆写卡片漏带游戏出处
- **报告**：2026-12-22（独立审查例句声音时指出）
- **真实性**：✅ 真 bug。app 外浮窗新建卡片带游戏出处（`fushi/lib/src/lookup/overlay_bridge_handlers.dart` 的 `_mineEntry`），覆写（同文件 `_updateEntry`）另抄了一份制卡上下文，漏了 `sourceLink` 与 `documentTitle`。例句声音靠出处判断句子是不是游戏台词（`fushi/lib/src/anki/mining_sentence_tts_repository.dart` 的 `sentenceTtsAppliesTo`），于是在游戏里覆写卡片会写进朗读音；来源标题也被写空。同类：应用内查词共用的 `fushi/lib/src/pages/implementations/dictionary_page_mixin.dart` 覆写路径同样漏 `sourceLink`、标题取错来源（texthooker 页来源是 `game`，不会配朗读音，但标题会被写空）。
- **[x] ① 已修复** — 每个面只留一处构造：浮窗新建与覆写都走 `writeOverlayNote`，`DictionaryPageMixin` 都走 `_cardMiningContext`。旧卡没有出处链接时后端仍不新加（`contextForExistingSourceNote`）。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/overlay_overwrite_game_origin_test.dart`（新建 / 覆写都带游戏出处且不合成；无游戏会话时照旧合成）；`fushi/test/pages/dictionary_page_mixin_injection_test.dart`（覆写带宿主出处与标题）。
- **备注**：盘点其余覆写路径：小说、PDF、漫画、音乐、视频的新建与覆写本就共用一份上下文。游戏台词浮窗（`gal_hook_mining_coordinator.dart`）覆写时有意不给新出处，来源是 `game`，不会配朗读音，未动。
