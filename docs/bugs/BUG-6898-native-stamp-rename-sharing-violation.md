## BUG-6898 · Windows 并发备原生库时戳记改名偶发共享冲突（错误 32）
- **报告**：2026-12-30（托管 Windows 机器，#5887 与 #5900 的 CI 各一次）
- **真实性**：✅ 真 bug，三层根因：
  1. **直接触发点**：`tool/native_libs.ps1` `Copy-NativeFromSibling` 排除自身只做了简单字符串比较（`($wt -replace '\\', '/').TrimEnd('/') -ieq $selfN`）。托管 Windows Runner 上 `%TEMP%` 带 8.3 短路径 `C:\Users\RUNNER~1\...`，而 `git worktree list --porcelain` 返回展开后的长路径 `C:/Users/runneradmin/...`，比较为假——于是自身 worktree 未被排除且排在候选第一位（主 worktree），6 个并发 worker 在 `SEED_RACE_PS1` 中反复把自身当兄弟 worktree，对目标 `.source` 调 `stamp-check` 并自拷。
  2. **根本机制缺口**：`tool/native_crates.py` `stamp_holds` 用 CPython 普通 `open()` 读 `.source`（Windows MSVCRT 默认 `FILE_SHARE_READ | FILE_SHARE_WRITE`，不含 `FILE_SHARE_DELETE`），并发 `PosixRename`（`FileRenameInfoEx` + `FILE_RENAME_FLAG_POSIX_SEMANTICS`）要求目标的所有打开句柄共享 `FILE_SHARE_DELETE`，撞上即报 Win32 错误 32（`ERROR_SHARING_VIOLATION`）；同类缺口还有 `tool/native_crates.py` `stamp_write` 走经典 `os.replace`（`MoveFileExW`）、`tool/native_libs.ps1` / `tool/native_atomic.ps1` 拷库用 `Copy-Item`（不保证源句柄带 `FILE_SHARE_DELETE`）、`tool/native_libs.sh` 排除自身未兜底 `-ef`，以及 `tool/native_atomic.ps1` 未包含 BUG-6407 按文件 ID 占用的临时硬链接处理与失败时的 `FileProcessIdsUsingFileInformation` 占用进程诊断。
  3. **库与戳记分两次换**：库先改名、再单独算戳记内容并改名，两个进程交错就会留下一个的库配另一个的戳记。各进程拷的副本 mtime 相同时看不出来；拷法一旦不保留 mtime（`FileStream.CopyTo` 就不保留），后写的戳记随时对不上库，表现从错误 32 变成偶发「戳记失效、白白重拷重编」。来源的核对也有同样的空子：拷完再问「来源现在的戳记对不对」，问到的可能是拷完之后才换上去的另一份。
- **[x] ① 已修复** —
  - `tool/native_crates.py` 新增 `place <键> <来源> <库> [--from-store | --to-store]`，是库与戳记落位的唯一实现：共享删除打开来源 → 拷到唯一临时名并写回来源的 mtime → 核对**拷到的这一份**（大小 + mtime）就是来源戳记写的那一份 → 在 `native/<crate>/prebuilt/.placing.lock` 的文件锁里把库和戳记一起换上。`stamp-write` 走同一把锁；`stamp-check` / `host-stale` 读到对不上时在锁里再读一次，不会把换到一半的状态当结论。锁由系统排队、随进程消失，没有轮询与重试。
  - `tool/native_libs.ps1` / `tool/native_libs.sh` 的拷兄弟、取本机仓、存本机仓都改调 `place`，删掉各自的拷贝、改名与写戳记（`stamp-json` 命令随之删除）。存本机仓也核对拷到的内容，别的调用中途换掉的库不会以错误的键进仓。
  - Windows 上读戳记与来源用 `CreateFileW(FILE_SHARE_READ | WRITE | DELETE)`，落位用 `FileRenameInfoEx`（POSIX 语义，含 BUG-6407 的临时硬链接替换；非 NTFS 退回 `os.replace`）。
  - `Copy-NativeFromSibling` 用 `Test-SameNativePath`（卷号 + 文件索引）排除自身，sh 用 `-ef`。
  - `tool/native_atomic.ps1`（构建脚本的落位）：拷贝共享删除且保留来源 mtime；改名失败时报出步骤与占用进程；临时文件删不掉时 `Write-Warning` 出路径，不再静默。
- **[x] ② 已加自动化测试** — `tool/native_crates_test.py`：
  - `HostStaleTest`：`test_library_and_stamp_are_placed_as_one`（mtime、大小、键各不同的来源并发落位，读者不许看到错配）、`test_a_reader_waits_for_the_stamp_of_a_library_that_is_being_placed`、`test_a_copy_of_something_else_than_the_stamp_names_is_not_placed`、`test_an_open_reader_blocks_no_rename`。
  - `NativeLibsSeedingTest`：6 路并发写（交替取兄弟与 mtime 不同的本机仓副本）+ 2 路读者，读者见到库就必须见到对得上的戳记；junction 别名回归；`test_atomic_rename_diagnostics_and_share_delete_contract` 增加 mtime 保留与残留临时文件告警。
  - 用例里的 junction 已登记进 `windows_junction_sites_guard_test.dart`；跑这份脚本的两份 Dart 测试经 `fushi/test/helpers/dir_links.dart` 声明 `dir-links` 能力，只派给走得通 junction 的节点。
- **备注**：2027-01-02 在 Windows 11 真机上真跑：`test_concurrent_sibling_copies_run_with_file` 连跑 50 次 50 次绿；逐条去掉修复（锁、两处 mtime、来源核对、读者等锁、共享删除、路径判等）对应用例都变红。
