## BUG-6031 · legacy-download-backend-unconfigured-white-screen
- **报告**：2026-12-10（用户：「我电脑和手机更新后直接白屏打不开」「进不去主界面」，debug 3.4.2-debug.36884+4926ad7，Windows + iOS）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/models/download_center_host.dart` `legacyDownloadBackend` 只 `on ArgumentError`，而 `buildVideoDownloadBackendIdentity`（`packages/fushi_engine/lib/media/video/download/video_download_backend_identity.dart:99/113`）自 b6957c8cef6 / 95514b028ba（12-02）起改抛 `VideoDownloadBackendUnavailable`；放大点 `fushi/lib/main.dart` 在 `appModel.initialise()` 之后无条件跑依赖偏好的装配；**第二个独立根因（影响所有人）**：`fushi/lib/main.dart` `_FushiReaderAppState.initState` 与 `fushi/lib/popup_main.dart` 在偏好装载前当场读偏好仓库装 `FushiToast.mineNoticeFilter`，841ac13704c / 02cba4670a4 引入）
- **[x] ① 已修复** — 解析改接 `VideoDownloadBackendUnavailable`；main 的初始化后装配在 `initialise()` 前经 `AppModel.runAfterFirstInitialise` 登记，由 AppModel 在初始化成功的那一刻执行一次（`AfterInitialiseWiring`；失败时走不到、重试成功时补跑，main 不读装载状态、ready-check 额度不增），顶层错误钩子提到 `ErrorLogService.init()` 之后立刻装；主进程 / 弹窗进程的 `mineNoticeFilter` 改成每次现读的闭包
- **[x] ② 已加自动化测试** — `fushi/test/models/legacy_download_backend_unconfigured_test.dart`、`fushi/test/startup/after_initialise_wiring_test.dart`、`fushi/test/startup/mine_notice_filter_lazy_guard_test.dart`；真机证据：用户白屏现场的真库快照经 Windows 离屏 runner 起修复后的 app，`home=true initialised=true initError=null`，首页截图正常
- **备注**：坏包 36884 已从 `fushi-debug-rolling` 删掉资产，`update-manifest` 的 `latest-debug*.json` 回指 34857；TestFlight 上的 36884 需在 App Store Connect 手动过期。

### 现场（用户 Windows 安装版 error_log）

```
[16:28:40.747] AppModel.initialise
Set the qBittorrent address in download settings.
#0 buildVideoDownloadBackendIdentity (video_download_backend_identity.dart:113)
#1 DownloadCenterHost.legacyDownloadBackend (download_center_host.dart:1055)
#2 VideoDownloadLegacyImportStep.prepare (video_download_legacy_importer.dart:323)
...
[16:28:40.751] UncaughtZone
Bad state: 偏好还没装载：偏好只在 AppModel 初始化完成后读
  AppModel.prefsRepo ← AppModel.moduleVisibility ← srsModuleEnabledProvider
  ← srsAppRuntimeProvider ← installSrsAppRuntime ← main.dart:979
[16:29:02] UncaughtZone  Bad state: No ProviderScope found（PresentWatchdog 30s 无一帧上屏）
```

`session_marker.json`：`initialised:false`，`init_step_breadcrumb` 停在 open-database。

### 根因

v183 宿主步骤 `n1/legacy_plans_final`（`VideoDownloadLegacyImportStep`，失败策略默认 `abortStartup`）
在 `prepare()` 开头解析旧下载计划的后端。没配外接后端时（qB 地址空、选了下载设备但没选哪台；
**iOS 没有内置引擎，`auto` 直接解析到 qB，绝大多数 iOS 用户都落在这里**）身份构造抛
`VideoDownloadBackendUnavailable`。解析函数注释写着「没配可用的外接后端：旧计划照样导入、标
needsAttention」，但 catch 的还是 12-02 之前的 `ArgumentError`，异常漏出步骤 → 初始化失败。
这一步在步骤完成前每次启动都重跑，所以是必现、持续白屏。12-04 的 34857 还没有 v183 步骤，不触发。

初始化失败本该落到「初始化失败」屏，但 `main.dart` 在 `initialise()` 返回后无条件执行
`installSrsAppRuntime` 等装配，一读偏好就抛 `PrefsNotLoadedError`，main 余下部分（含
`installTopLevelErrorHooks`）全部跳过，用户看到的是白屏 / 纯色窗口而不是出错页。

### 修复

1. `legacyDownloadBackend` 改接 `VideoDownloadBackendUnavailable`（`ArgumentError` 已没有任何抛出点）。
2. main：顶层错误钩子提到 `ErrorLogService.init()` 之后立刻装；初始化后装配收进 `wireAfterInitialised`，在
   `initialise()` 之前经 `AppModel.runAfterFirstInitialise` 登记，由 AppModel 在 `_initialiseOnce` 成功末尾执行一次
   （`AfterInitialiseWiring`）：失败时走不到，出错页重试成功时补跑。main 不再自己读 `isInitialised`，
   `fushi_preferences_via_prefs_core` 的 ready-check 额度保持不变（PR 首版把它 +1，被「放行面只减不增」门拦下）。

### 第二个根因：首帧就读偏好（所有人白屏）

真库离屏复测（只修了上面那处时）抛：

```
PrefsNotLoadedError was thrown building UncontrolledProviderScope
#3 _FushiReaderAppState.initState (main.dart:1522)   FushiToast.mineNoticeFilter = ref.read(preferencesRepositoryProvider).mineNoticeShown
```

根组件 `initState` 在 runApp 后的首帧执行，早于 `AppModel.initialise()`。原来装的是 `appModel.mineNoticeFilter`
这个方法 tear-off（调用时才读偏好），12-05 / 12-10 的「去 AppModel 直取 prefsRepo」重构把它改成当场
`ref.read(preferencesRepositoryProvider)`，偏好没装载就抛，整个根组件起不来——与下载后端无关、所有用户都白屏
（12-10 的 9c70db9 调试包同样带着）。弹窗进程 `popup_main.dart` 同样在 `initialiseForDictionaryPopup()` 之前当场读
`appModel.prefsRepo.mineNoticeShown`，抛了之后弹窗进程连初始化都不开始。顶层错误钩子当时装在 main 末尾，
首帧构建异常没有落盘，所以用户日志里看不到这一条。
