## BUG-5915 · develop 红：settings_single_declaration_ratchet 的 Card media 手工搜索登记 19→22
- **报告**：2026-12-07（local_gate 对 #5002 实跑查出，develop 尖端 FETCH 同样红）
- **真实性**：✅ 真 bug（守卫红）。`fushi/test/settings/settings_single_declaration_ratchet_test.dart`「schema 树里的 bodySearchEntries 手工搜索登记只减不增」与「CtlBodyPage 的页与条目数只减不增」：`Card creation › Anki › Card media` 的手工 `SettingsBodySearchEntry` 从基线 19 涨到 22（`fushi/lib/src/settings/settings_schema_card_creation.dart` 的 `bodySearchEntries:`）。新增来自 2026-12-06 起的句子音频改动（0990c01a79 sentence audio format row、b227b01e0e 无字幕句子音频、7ada202dd5 句子音频跟随音量），经 #4448 / #4449 等集成合入。
- **[ ] ① 未修复** — 应把新增的三条改成 schema 行（单一声明），而不是上调棘轮基线。
- **[ ] ② 未加自动化测试** — 守卫已在；修复后它转绿即可。
- **备注**：develop 有必过 status `gate` 后（docs/agent/rules-detail.md「合并走集成 PR」），这条红会让所有 PR 的 `local-gate/tests` 红、`gate` 写不出来，优先修。
