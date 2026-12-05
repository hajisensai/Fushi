## BUG-5851 · overlay-mine-sentence-bridge-never-reaches-repo
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：✅ 真（develop 已有，非第 3 批引入）。`fushi/test/lookup/overlay_mine_sentence_behavior_test.dart` 5 条用例 20s 内 mine 桥一直没调到 `repo.mineEntry`，本机与 linux 都红。根因未定位。
- **[x] ① 已修复（3f7b61ed4c，第 6 批 `arch/b6-bugs-misc` 核对后结案）** — 根因在测试接线：0242db7074 删掉裸后端回退后，制卡桥只读 `AppModel.ankiRepositoryReader`，而这几个用例只给了 `fakePlatformServices` 的仓库工厂、没注入它，读时抛 `LateInitializationError`，桥走兜底回包、永远到不了 `repo.mineEntry`。新增 `fushi/test/helpers/mining_app_model.dart` 按 `main.dart` 同形接线，三个 app 外制卡桥用例（含 `mine_failure_exactly_once`、`overlay_find_mined_matches_allow_dupes`）统一用它。
- **[x] ② 已加自动化测试** — 原用例即回归测试：integration/batch6 尖端 0588ed2bc5 上 `overlay_mine_sentence_behavior_test.dart` 全绿。
- **备注**：develop 已有。
