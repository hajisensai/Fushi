## BUG-5804 · reader-audiobook-anchor-seek-test-missing-study-offset
- **报告**：2026-12-02（PR 4733 第 16 轮定向测试发现，develop 上同样红）
- **真实性**：✅ 真红（不是并发伪红：local 与 self-linux 都红）。`fushi/test/reader/reader_audiobook_anchor_seek_test.dart`「chapter click seeks the chosen anchored subchapter」断言点「Part Two」（同 spine、锚点 char 100）后音频定位到第二句，实际 `startMs=0`（首句）。根因：G4（`f0d42ecbb3`，已在 develop）把 `_entryStartCue` 改成「有 `cueStudyOffset` 才按锚点取句，没有就退回 `ctrl.sectionFirstCue(e.index)`」（`fushi/lib/src/reader/reader_audiobook_panel.dart:225`），测试的面板没传 `cueStudyOffset`，于是同 spine 的子章节落回整个 spine 的首句。生产两处入口都传了（`reader_fushi/chrome.part.dart:2938`、`reader_quick_settings_sheet.dart:1480` 透传），但 `ReaderAudiobookPanel.cueStudyOffset` 仍是可空参数，「不传就静默退回 spine 首句」这条退路本身就是 HBK040 的回归口子。
- **[ ] ① 未修复** — 根本方案：`cueStudyOffset` 改成必填（快捷设置那条透传同样必填），删掉 `studyOffsetOf == null` 的退路；测试按生产换算传入映射。属 G4（章内坐标）的契约，不在 PR 4733（有声书位置类型）的范围内，留给 G4 归属方。
- **[ ] ② 未加自动化测试** — 现有 `reader_audiobook_anchor_seek_test.dart` 补上映射后即是回归测试。
- **备注**：
