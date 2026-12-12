## BUG-5811 · develop-regex-capture-ledger-bypassed
- **报告**：2026-12-03（PR #4679 合流 develop 后的定向测试）
- **真实性**：✅ 真问题（develop 自身）。`fushi/test/build/regex_declaration_body_guard_test.dart` 报 4 个与 PR #4679 无关、内容与 `origin/develop`（41bef0998e 之后）逐字相同的文件超账：`test/tools/dist_shim_update_test.dart` 0 → 1（`:436` `UPDATE_STALE_MIN=(\d+)`，扫的其实是 shell 脚本）、`test/utils/jp_codepoint_fold_test.dart` 0 → 2、`test/helpers/native_registry.dart` 4 → 5、`test/media/audiobook/image_chapter_pause_cancel_test.dart` 0 → 1。账本（`fushi/test/build/regex_dart_source_capture_ledger.dart`）最后一次更新是 2739df7ca1（2026-12-02 15:12），这些捕获是之后并行合入 develop 的提交带进来的（如 5bfdd4013b，同日 19:12）。
- **根因**（初步判断，未逐条核对快门选套件的实际记录）：账本守卫只在全量里跑，PR 快门按「直接受影响的测试」挑套件，改 `dist_shim_update_test.dart` 这类文件的 PR 不会触发 `regex_declaration_body_guard_test`，并行合入的 PR 各自绿、合在一起就超账。另有一处扫描器误判：`dist_shim_update_test.dart` 的文本来自 `slot.sh` / shim 脚本（`_slot()` / `installed('shim')`），不是 Dart 源码。
- **根本方案**：① 让 PR 快门把「扫描 `test/` 全目录的账本型守卫」挂到任何 `test/**/*.dart` 改动上（`pr_tiered_gate` 的受影响判定按守卫的扫描面派生，而不是按 import）；② 扫描器追 `_slot()` / `installed()` 这类读非 `.dart` 文件的 helper 时判为非 Dart；③ 其余三处改走 `dart_decl_ast.dart`。
- **[ ] ① 未修复** — 不在 PR #4679 的范围内，交 develop 侧处理。
- **[ ] ② 未加自动化测试** —
- **备注**：PR #4679 自己的超账见 BUG-5810。
