## BUG-6395 · 弹窗开着时正常退出，下次启动被误报成查词闪退

- **报告**：2026-12-13（应用内反馈 KHMoUXnGzc，Windows 3.4.2-debug.36988：「12:51、12:53、13:10 三次在全局查词时闪退」）
- **真实性**：✅ 真 bug（误报）。三次「闪退」的唯一来源是日志里的 `Lookup.crashRecovered`。同一时段没有 `Process.previousExitUnclean`、`Process.windowsErrorReport`、`Process.windowsCrashSummary`，也没有 hang 记录；同一份日志里真正的异常退出（12-11 三次、12-12、12-13 18:00）都有 `previousExitUnclean`。也就是说会话标记没有把这三次判成「停在前台时没了」。
  - 根因：`fushi/lib/src/utils/misc/error_log_service.dart` 的 `ErrorLogService.init`（改前 :331–:369）见到查词 / 导入面包屑残留就直接记「崩溃」，不看上次会话是怎么结束的。退出链不关弹窗、不清面包屑，所以弹窗开着时关掉 app，下次启动必报一次。活动面包屑（`previous_exit_log.dart` 的 `describeActivityBreadcrumb`）早已按会话判定定严重级，查词 / 导入这两处旧写法没有接上。
- **[x] ① 已修复** — 查词、词典导入（含 native 步进文件）的残留改由 `takeActivityBreadcrumbs` 读出，与活动面包屑走同一个判定：停在前台没了才算严重，正常退出 / 退出途中 / 后台回收只作诊断。`ErrorLogService.init` 不再自行下结论。日志标签由 `Lookup.crashRecovered` / `DictImport.crashRecovered` 统一为 `Process.activityCrashRecovered`（活动名 `lookup` / `dict_import` / `dict_import_native_step`），并因此进入闪退报告正文。文件名不变，升级前的残留照常读出。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/lookup_crash_breadcrumb_test.dart`、`fushi/test/utils/misc/import_crash_breadcrumb_test.dart`、`fushi/test/storage/diagnostics_directory_test.dart`。
- **备注**：启动步进面包屑（`AppInit.hangRecovered`）不并入：它记的是卡住，用户关掉卡住的窗口也算正常退出，但卡住本身仍是问题。诊断段只保留本次启动的内容，所以这三次究竟是正常退出还是退出途中 / 后台结束，日志里分不出来。同一反馈里 18:00 的崩溃是另一件事，见 BUG-6396。
