## BUG-6002 · 应用外查词「改句子」与「改句子音频」互斥；PC 改句子弹出后台 Fushi 窗口
- **报告**：2026-12-09（应用内反馈 7kbmnugTRi，反馈人称之前反馈过未改）
- **真实性**：（未读码定位，待查：改完句子音频后只剩「立即制卡」、改完句子后同样；PC 改句子会把主窗 Fushi 弹到前台）
- **[ ] ① 未修复** — 未处理，待另开一轮（相关代码 `fushi/lib/src/lookup/pre_mine_sentence_edit.dart`、`overlay_bridge_handlers.dart`、`main_window_excursion.dart`）
- **[ ] ② 未加自动化测试** —
- **备注**：同簇 kf6HhxQC80（PC 应用外悬浮球「应用外查词」无任何弹窗，日志里无查词记录，需复现步骤）。
