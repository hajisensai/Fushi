## BUG-6379 · 快门选测漏选：守卫只写目录常量、文件名另外拼时，改被读文件选不中它
- **报告**：2026-12-23（PR #5490 审查）
- **真实性**：✅ 真 bug。快门（PR 的 affected-tests、本机门的快门选测、推送前预检）按测试源码里的路径
  字面量选测。守卫把目录写成常量、文件名另外拼（`'$_dir/$name'`）时，提取到的只有目录；目录下超过
  60 个文件就不触发（`fushi/tool/test_flow/pre_push_selection.dart` 的 `budgetTrigger`）。例：改
  `FloatingBallGeometry.java` 选不中核对两端常量的 `system_floating_ball_native_guard_test.dart`。
  以前改 `fushi/android/` 必跑全量，盖住了这个洞；收窄全量触发面之后 gate 会在守卫没跑时变绿。
- **[x] ① 修复** — 选测规则收进 `fushi/tool/test_flow/app_test_selector.dart`，加「按文件名命中」：测试或它
  相对 import 闭包里的文件写出了改动文件的文件名（含 `'$name.java'` + 词干的拆写）就选中；重名文件再要求
  闭包里引用了它的上级目录。
- **[x] ② 自动化测试** — `fushi/test/build/fast_gate_selection_premise_guard_test.dart`：对真实仓库里每个
  不判全量的文件，用独立的字面量规则找出点名它的测试，漏选一个就红。规则本身的边界在
  `fushi/test/tools/app_test_selector_test.dart`。
- **备注**：脚本 A 调脚本 B、测试只点名 A 时，改 B 仍选不到。根 `tool/` 的改动由 `ci-config-gate.yml` 整批跑到，但它不是必过检查，只显示红、不拦合并。
