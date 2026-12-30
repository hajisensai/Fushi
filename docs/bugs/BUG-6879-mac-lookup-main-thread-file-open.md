## BUG-6879 · Mac 查词偶发卡住：主线程每次查词都新建 / 删除标记文件
- **报告**：2026-12-25（用户：「mac查词慢 优化一下」）
- **真实性**：✅ 真 bug。用户 Mac 的 `jank_log.txt` 里，视频页查词前后主线程反复卡 0.4–1.0 s，而进程 CPU 只有 3%–14%：在等，不在算。对运行中的 app 采样，主线程有数百个样本停在 Dart 同步 `File.open` 的 `open()` 系统调用里（AOT 无符号，具体调用点按代码路径推定）。
  根因：`ErrorLogService.markLookupStackDepth` / `clearLookupBreadcrumb`（`fushi/lib/src/utils/misc/error_log_service.dart`）在弹窗每次显示时同步新建 `lookup_crash_breadcrumb.txt`、关闭时删除；`SessionMarker._write`、`ActivityBreadcrumb.mark/clear`（`fushi/lib/src/diagnostics/previous_exit_log.dart`）同样每次「打开 + 截断 + 写 + 关闭」。BUG-4943 去掉了 fsync，但打开 / 新建 / 删除仍要改文件系统元数据，磁盘忙时会排队。
- **[x] ① 已修复** — 新增 `HeldMarkerFile`：句柄常驻、原地覆写、空格补齐不截断，清除 = 抹成空白。查词 / 活动面包屑与会话标记都改用它；查词文件在弹窗显示之前就由 IO 线程打开。仍是同步写进页缓存，崩溃留痕语义不变（唯一例外：后台打开尚未完成的那一瞬，内容等打开后立刻写）。读取端把空白当作没有标记，读出后原地清空而不是删除。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/held_marker_file_test.dart`；`fushi/test/diagnostics/diagnostic_marker_no_fsync_guard_test.dart` 加守卫：运行中反复写的标记不得在主线程打开 / 新建 / 删除文件。
- **实测**（同一台 Mac、磁盘 240–350 MB/s 负载，Dart 脚本交替跑，「显示 + 关闭」各 600 次）：旧 中位 5.47 ms / p99 989 ms / 最慢 1673 ms / 超过 50 ms 70 次；新 0.06 / 0.1 / 5.8 ms / 0 次。
- **备注**：量的是文件操作本身，尚未用新构建在真 app 里复测查词。与互联无关：该用户三条配对地址的「用这台服务器查词典」都是关的，查词不等远端。
