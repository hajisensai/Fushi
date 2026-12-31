## BUG-6898 · Windows 并发备原生库时戳记改名偶发共享冲突（错误 32）
- **报告**：2026-12-30（托管 Windows 机器，#5887 与 #5900 的 CI 各一次）
- **真实性**：✅ 真失败，占用者未查明。`tool/native_crates_test.py` 的 `test_concurrent_sibling_copies_run_with_file` 里，`tool/native_atomic.ps1` 的 `PosixRename` 对戳记 `<产物>.source` 返回 32（ERROR_SHARING_VIOLATION），一次 1 个进程、一次 3 个；2 MB 的产物本身从没失败。
- **[ ] ① 未修复** — 32 说明源或目标正被某个不共享删除的句柄打开。这个用例里我们的代码只读兄弟 worktree 的戳记，不读目标戳记，所以占用者多半是用例之外的进程（未证实）。下一步：失败时用 `FileProcessIdsUsingFileInformation` 把源和目标各自的占用进程写进报错（`packages/fushi_engine/lib/platform/windows_posix_rename.dart` 已有同样的诊断），拿到一次现场再定修法。不要直接加重试。
- **[ ] ② 未加自动化测试** — 现有用例会偶发变红，就是它的复现。
- **备注**：另有一处同类隐患：`native_crates.py` 的 `stamp_holds` 用普通 `open()` 读戳记，不共享删除，真实并发（一边 `-Check` 一边备库）时也会挡住改名。这项检查在 Windows 工作流里，不影响必过检查 `gate`。
