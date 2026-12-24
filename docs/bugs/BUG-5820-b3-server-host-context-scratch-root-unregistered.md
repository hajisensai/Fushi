## BUG-5820 · integration/batch3 守卫红：fushi_server 的 server_database_host_context.dart 直接取 scratchRootDirectory 未登记
- **报告**：2026-12-03（d2-backup 流定向测试时发现；与 d2-backup 改动无关，基线 integration/batch3 上即红）
- **真实性**：✅ 真 bug（守卫红）。`packages/fushi_server/lib/src/server_database_host_context.dart:22` 组根表时直接调 `scratchRootDirectory()`，而 `fushi/test/storage/scratch_root_guard_test.dart:114`「专属临时根本身（跨进程共享层）的调用点逐个登记」的白名单里没有这个文件（d2-core 新增服务端开库上下文时漏登记）。
- **[x] ① 已修复**（已核实合入 `develop @ d0668e7b`：`packages/fushi_server/lib/src/server_database_host_context.dart:33` 已改用 `paths.scratch.path`，不再直接调用 `scratchRootDirectory()`） — 归 d2-core / 服务端：要么把该文件作为「根的解析」调用点登记进守卫白名单（它确实是在组 StorageRootTable，与 `server_paths.dart` 同类），要么改从 `server_paths.dart` 已解析的根取，不再第二处解析。
- **[x] ② 已加自动化测试**（已核实：`fushi/test/storage/scratch_root_guard_test.dart` 守卫覆盖） — 守卫本身即自动化测试，修复后转绿即可。
- **备注**：d2-backup 流（PR #4838）未改这两个文件，只登记。
