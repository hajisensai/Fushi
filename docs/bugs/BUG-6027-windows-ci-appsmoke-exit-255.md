## BUG-6027 · Windows CI appSmoke 恒以 255 退出（develop 既有）
- **报告**：2026-12-10（集成 PR #5075 的托管 `windows` job 红，分型时发现 develop 尖端同样红）
- **真实性**：✅ develop 既有，必现。`Build and Test Android / macOS / Linux / Windows` 的 `windows` job 在「Run Windows comprehensive automation contract」一步 `.\ci\comprehensive-test.ps1 -Platform windows -Only appSmoke` → `[windows/appSmoke] exited with 255 (flutter drive --target=integration_test/app_smoke_test.dart --driver=test_driver/integration_test.dart -d windows)`：
  - develop 尖端 `3849946746` 的定时 run 48377458958（job 148590783358，2026-12-09T19:53Z）；
  - 同一天基于 develop 的其它分支全部一样：`claude/i18n-split`（job 148300173867）、`claude/test-perf-timing-balance-06896e`（148326493761、148376360267）、#5075 两轮（148425505833、148558321755）。
  - 根因未查清：CI 只打出退出码，`flutter drive` 的 stdout / 集成日志写在 runner 的 `.codex-test/comprehensive/<时间戳>/` 里、没有上传成 artifact。
  - 本机 `fushi/tool/run_windows_itest.ps1 integration_test\app_smoke_test.dart`（集成分支 `de98884761`）复现到 `App should render at least one Scaffold within 90 seconds`，但第一处错是 `MissingPlatformDirectoryException(Unable to get application documents directory)`（`AppModel._prepareRuntimeDirectories` → `registerAppStorageRoots` → `AppDatabaseHostContexts.liveRoots`，`fushi/lib/src/storage/app_database_host_context.dart:60`）——那是本机隔离 runner 改了 USERPROFILE 后没有「文档」已知文件夹，CI runner 不隔离，未必是同一个原因；另外在 AppModel 初始化开始之前就有一条 `Bad state: 偏好还没装载：偏好只在 AppModel 初始化完成后读`（`app_model.dart:1581` `PrefsNotLoadedError`，首帧有东西提前读 `prefsRepo`），同样待查。
- **[ ] ① 未修复** — 先让 CI 在 appSmoke 失败时把 `.codex-test/comprehensive/` 上传成 artifact（或把 stdout 尾部打进 job 日志），拿到真实失败原因再修；同时查本机隔离 runner 缺「文档」目录的问题与首帧提前读偏好的调用点。
- **[ ] ② 未加自动化测试** — 修好后就是 appSmoke 本身（windows job）。
- **备注**：不挡 #5075（托管侧只有 `ci-required` 快门算数，windows 不在其中；集成分支与 develop 表现相同）。
