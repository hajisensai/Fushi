## BUG-6819 · AnkiConnect / AnkiMobile 刷新后选中的牌组变成另一个
- **报告**：2026-12-24（GitHub issue https://github.com/hajisensai/Fushi/issues/5726）
- **真实性**：✅ 真 bug。这两个后端拿列表下标当牌组 / 笔记类型 id，刷新后又先按 id 对回：Anki 里增删一个排在前面的牌组，旧下标照样命中，只是命中了相邻的另一个，按名字兜底走不到；笔记类型同样错位，字段映射跟着被改写。清单全局一份、选中项随 Profile 走，所以切 Profile 也会撞上。
- **[x] ① 已修复** — AnkiConnect 改存 `deckNamesAndIds` / `modelNamesAndIds` 的真实 id，AnkiMobile 改用名字派生的稳定 id（复用 `AnkiSyncMiner.stableIdFor`）。旧存档里的下标不和真实 id 比（内置牌组的真实 id 就是 1），刷新时只按名字对回；旧 Profile 快照叠到新清单上时在 `AnkiSettings.fromJson` 按名字换成真实 id，名字也对不上则视为未选中。
- **[x] ② 已加自动化测试** — `packages/fushi_anki/test/ankiconnect_selection_by_real_id_test.dart`、`fushi/test/anki/ankimobile_repository_test.dart`、`fushi/test/profile/profile_keys_test.dart`。
- **补充（2026-12-25 合并审查）**：id 换代后第一次刷新，非默认组合里继承来的牌组 / 笔记类型会被悄悄拆成「单独设置」，以后改默认组合不再跟随。根因：活设置载入时按名字对回了新 id，库里的快照还是旧下标，`rebaseComboDocument` / `WorkScopedAnkiSettingsStore.write` 拿两边直接比，把同一个牌组当成「改了」。
  修复：库里的行在唯一读取口 `ComboRepository.rowsOf` 就按此刻的清单对过（`ProfileKeys.reconcileStoredAnkiIds`），导入文件同样；作品会话写入时「写入前的值」按这次写入的清单表示。
  测试：`fushi/test/profile/combo_repository_test.dart`（非默认组合里刷新仍继承、真换牌组照样拆）、`fushi/test/profile/work_profile_combo_layers_test.dart`（作品会话里刷新不写进绑定组合）。
- **备注**：没有连真实 Anki / AnkiMobile 验证。已经因为这个问题选错的牌组无法自动识别，要用户重新选一次。
