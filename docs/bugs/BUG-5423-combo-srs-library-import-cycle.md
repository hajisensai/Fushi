## BUG-5423 · combo-srs-library-import-cycle
- **报告**：2026-11-25（用户：组合阶段 6 开发中发现，Claude 登记）
- **真实性**：✅ 真问题（守卫红）。`fushi/test/build/import_cycle_guard_test.dart` 的「lib/ 最大 import 环不超过上限」在组合阶段 5 分支 `claude/combo-stage5-merge-into-shared`（540d907a01）上比 `origin/develop` 多出 `lib/src/srs/srs_library.dart`、`lib/src/srs/srs_library_merge.dart`、`lib/src/pages/implementations/srs/srs_library_switcher.dart`、`lib/src/pages/implementations/srs/srs_library_merge_dialog.dart` 四个文件。根因：`srs_library.dart` / `srs_library_merge.dart` 直接 import `models/app_model.dart`（取 `appProvider`），`srs_library.dart` 还 import `profile_view_model.dart`；而 `profile_view_model.dart` 为了在 provider 里装 `SrsLibraryMerger` 反向 import `srs_library_merge.dart`，四个文件于是进了 AppModel 所在的强连通分量。阶段 4（PR #4407）/ 阶段 5（PR #4409）引入，阶段 6 没有再加（阶段 6 的新界面已改成注入 `ComboEditing` 接口，不进环）。
- **[x] ① 已修复** — 按「底层只收注入的依赖、AppModel 装配放在本来就读 AppModel 的一侧」拆：
  - 阶段 4 部分（PR #4407 重叠到 develop 时，`claude/combo-stage4-srs-library` 23d2fc113a）：`srs_library.dart` 只收 `FushiDatabase` / 组合仓库，不再 import `app_model.dart` / `profile_view_model.dart`。
  - 阶段 5 部分（PR #4409 重叠到 develop 时，`claude/combo-stage5-merge-into-shared` b0b373367b）：`srs_library_merge.dart` 只收 `SrsLibraryMergeDeps`，读 AppModel / provider 的装配（`_srsLibraryMergerFor`）挪进 `profile_view_model.dart`（它本来就 import AppModel，不新增环成员）；确认框 `srs_library_merge_dialog.dart` 只依赖 `srs_library_merge.dart` 的数据类型，随之出环。`srs_library_merge.dart` 库文档写明这条约束。
- **[x] ② 自动化测试** — 现有 `fushi/test/build/import_cycle_guard_test.dart` 即回归测试（上限只许往下调），阶段 5 重叠后与其余定向测试同跑转绿。
- **备注**：阶段 6（PR #4410）重叠时若再引入 AppModel 依赖，同一守卫会红。
