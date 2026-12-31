## BUG-6976 · 制到 Fushi 复习的卡没有附加作品的自定义标签
- **报告**：2026-12-31（应用内反馈 zb9oIAdn1S：打开「新制卡时附加作品的自定义标签」后，书籍和视频制的卡都没有作品标签）
- **真实性**：✅ 真 bug。修前 `packages/fushi_engine/lib/srs/srs_miner.dart:806` 新建复习卡时用自己的 `_buildTags`（同文件 635 行）拼标签，只取 `settings.noteTags`，从不读作品标签；其余四个制卡目标（AnkiConnect、AnkiDroid、AnkiMobile、Anki 同步）各自先调 `newNoteUserTags` 再拼。「附加作品标签」要每个目标自己记得多调一步，复习这一处漏了，之后从复习导出 / 同步到 Anki 的卡同样没有。
- **[x] ① 已修复** — 新建卡的标签收成 `AnkiNoteComposer.newNoteTags` 一个入口（作品标签、分类、书名、合集一次拼完），五个制卡目标都改调它，读作品标签的那一步改成私有，目标拿不到半成品；覆写仍不带作品标签。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_mining_test.dart`（复习新卡带作品标签、开关关时不读、覆写不带）；`fushi/test/pages/mining_default_tags_wiring_static_test.dart` 枚举全部目录，谁绕过入口自己拼标签就红；`packages/fushi_anki/test/note_tags_nested_title_test.dart` 改测新入口。
- **备注**：直接制到 Anki（AnkiConnect）的路径代码上已会附加，没有在 Windows 真机上复现反馈人的环境。标签只加在合集上、音乐、没有作品出处的卡仍不附加（原有设计）。
