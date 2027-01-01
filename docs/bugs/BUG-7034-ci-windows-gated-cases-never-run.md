## BUG-7034 · ci-windows-gated-cases-never-run
- **报告**：2027-01-01（用户：发包门收尾时 `ctl_library_routes_test.dart` 的 Windows 路径用例没有机器能跑）
- **真实性**：✅ 真 bug。CI 的 Dart 测试都在 Linux 上跑，只许在 Windows 上跑的用例只有 Windows job 的 `.github/scripts/run_windows_only_tests.sh` 会执行，而它只 grep 文件头的 `@TestOn('windows')`；用例 / 分组上写 `testOn: 'windows'`（如 `fushi/test/ops/ctl_library_routes_test.dart:212`）或 `skip: !Platform.isWindows` 的不在清单里，在 CI 上一直零执行。`.github/workflows/build-multiplatform.yml` 决定要不要开 Windows job 的判据抄了同一条 grep，漏得一样。
- **[x] ① 已修复** — 判据收成脚本里的一份，认文件头 `@TestOn`、逐条 `testOn:`、`skip: !Platform.isWindows`、`skip: Platform.isWindows ? false/null : …` 与用例内 `if (!Platform.isWindows) return;` / `markTestSkipped` 几种写法（同时放行 Linux 的不算）；workflow 改用脚本的 `--match`，脚本进稀疏检出，判据自己出错就红、不当成「不是」。
- **[x] ② 已加自动化测试** — `fushi/test/build/windows_only_tests_list_guard_test.dart`
- **备注**：
