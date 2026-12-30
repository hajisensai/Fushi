## BUG-6908 · 给已有卡的词再制卡后不执行制卡后动作
- **报告**：2026-12-30（应用内反馈 Pj1CjbIZel：设了「制卡后关闭弹窗并继续播放」，给已有卡的词再制一张时弹窗不关）
- **真实性**：✅ 真 bug。「制卡后行为」由宿主逐个出口包 `closePopupAfterAcceptedMine`，只包了新制：`fushi/lib/src/pages/implementations/dictionary_page_mixin.dart`（`onMineEntry` 包了，`onMinedCardAction` / `onUpdateEntry` / `onQueueOverwrite` 没包）与 `fushi/lib/src/pages/base_source_page.dart` 相同。同类漏接：应用外查词窗的覆写与重写（`fushi/lib/src/lookup/overlay_bridge_handlers.dart` 的 `_handleUpdateBridge` / `retryQueuedMine`）；安卓独立查词窗 `popup_dictionary_page.dart` 声明听「查词」那一行，却一个出口都没接
- **[x] ① 已修复** — 触发点收成一处：`PopupMiningBridge.notifyingAccepted` 一次包住全部会让卡落地的出口，`DictionaryPopupLayer.onMineAccepted` 是宿主唯一要接的口子，旧的逐出口包装删掉；应用外两条桥共用 `_notifyMineAccepted`。只有卡被收下才触发，取消、失败、重复、只查看不触发
- **[x] ② 已加自动化测试** — `fushi/test/pages/close_popup_after_mining_test.dart`（四个出口 × 收下 / 排队 / 取消 / 失败 / 重复；弹窗构造点枚举守卫：没接 `onMineAccepted` 就红）、`fushi/test/lookup/overlay_mine_after_accepted_test.dart`（应用外覆写）、`fushi/test/pages/popup_dictionary_source_line_test.dart`（独立查词窗按查词那一行关窗）
- **备注**：真机未复测。伴屏与游戏串流的常驻词典面板不是弹窗，不接。
