## BUG-6198 · 辅助进程在切换「Anki 应用」后仍读旧选择
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/src/main/java/app/fushi/reader/AnkiDroidTarget.java:164`（develop）：选择存在 SharedPreferences，每个进程各缓存一份、互不通知；`:popup` / `:second_screen` 常驻时读到的是自己启动时的快照）
- **[x] ① 已修复** — 选择改存 `noBackupFilesDir/fushi_anki_target_preferred`，`AnkiDroidTarget.preferredPackage` 每次直接读盘、写入走临时文件 + 原子 move；旧 SharedPreferences 只在新文件不存在时读、首次写入时删除。不经主进程中转（原 PR 的 `AnkiTargetStateProvider` 方案会在主进程没跑时把它冷启动），提交 fdf1891735b
- **[x] ② 已加自动化测试** — `fushi/test/android/anki_kuma3_handler_contract_test.dart` 场景 `cross-process-target-sync-via-shared-file`（常驻副进程下一次调用即跟随、加卡落到新目标、旧键迁移、读盘失败照抛）；`fushi/test/android/ankidroid_parallel_build_guard_test.dart` 守卫「真相源是各进程直读的文件」
- **备注**：主进程切换后副进程「下一次调用」即生效；同一调用内由 `requirePermission` 解析一次并显式传参，不会一半落在旧那份。真机双进程复测待补。
