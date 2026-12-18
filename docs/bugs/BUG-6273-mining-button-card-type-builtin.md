## BUG-6273 · 制卡按钮的卡型下拉在内置笔记类型上只有「单词卡 / 单词 + 例句」
- **报告**：2026-12-18（用户：设置 › 制卡 ›「卡片内容」的卡型能选听力卡，「添加制卡按钮」里的卡型只有单词卡与单词 + 例句）
- **真实性**：✅ 真 bug。根因 `packages/fushi_engine/lib/srs/srs_miner.dart:286`（`srsMiningFieldNamesFor`）：内置类型（Lapis、Fushi 卡片）的「fieldId → 字段名」按**出厂映射的键**列，而出厂映射故意不含 `IsSentenceCard` / `IsClickCard` / `IsAudioCard`（Fushi 卡片还有 `IsClozeCard`），只有 `IsWordAndSentenceCard`。制卡方案编辑器与设置「卡型」行都经 `srsMiningSchemeFieldsFor` → `SrsMiningChoices` 拿这份字段名去认卡型开关（`CardTypeSwitches.of`），于是落进 Fushi 复习时只认出「单词 + 例句」一个开关。设置行在复习选项还没读到时不收窄，所以看起来能选全部卡型；制卡本身（`_effectiveMappingFor`）另外补了一遍类型记录的全部字段，所以只有选项缺、写卡不缺。
- **[x] ① 已修复** — `srsMiningFieldNamesFor` 对内置类型改按模板字段清单（`AnkiNoteTypeTemplate.fields`，与播种 `srsBuiltinNoteTypeIn` 同源）列全部字段；`_effectiveMappingFor` 里为绕开同一缺口另读类型记录补字段的那段删掉，直接用 `_fieldNamesFor`（同步，不再 await）。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_mining_card_type_test.dart`「scheme fields of built-in note types (BUG-6273)」：真实复习库上 `srsMiningSchemeFieldsFor` 对内置 Lapis / Fushi 卡片给出的字段名 = 模板全部字段，且认出的卡型 = 全部（Lapis 五种、Fushi 卡片含挖空六种）。去掉修复时两条都红。
- **备注**：Anki 目标不受影响（字段来自 Anki 笔记类型本身）。未在设备上点开编辑器复测。
