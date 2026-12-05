## BUG-5869 · app-icon-probe-notifies-during-build
- **报告**：2026-12-05（用户：无；F7 第二轮 f7-s2 跑定向测试时发现，`test/settings/settings_schema_coverage_test.dart` 在 Windows 本机稳定红、Linux 绿）
- **真实性**：✅ 真 bug（Windows 专属）。`AppIconPresetGrid.initState` → `_loadCurrentIcon`（`fushi/lib/src/pages/implementations/miscellaneous_settings_page.dart:52`）调 `loadAppIconCustomSupport()`；`_probeAppIconCustomSupport`（`fushi/lib/src/utils/misc/app_icon_apply.dart:51-59`）在 Windows 分支没有任何 `await`，`appIconCustomSupported.value = true` 在 initState 里**同步**执行——此时父级（`SettingsSearchTarget`）正在 build，分组脚注的 `liveListenable`（同文件 `:354`）挂的 `ListenableBuilder` 被 markNeedsBuild → 「setState() or markNeedsBuild() called during build」。Linux / iOS 上值保持 false 不触发通知，所以只在 Windows 红；进程内只在第一次进「应用图标」页时发生（探测结果缓存）。
- **[ ] ① 未修复** — 根本方案：「能否自定义图标」是进程常量，探测应在启动装配时做一次（与其它平台能力探测同处），页面只读 `appIconCustomSupported`，不在 widget 生命周期里触发会改全局 notifier 的探测；不用「先 await 一拍再赋值」这类延迟掩盖。
- **[ ] ② 未加自动化测试** — `settings_schema_coverage_test.dart` 的 appIcon 目的地在 Windows 上即复现；修复时补一条不依赖宿主平台的 widget 测试（伪造「支持自定义」的探测结果，进页面不得在 build 期通知）。
- **备注**：与 f7-s2 的结构改动无关（该路径不经下载中心 / 发现 / 浏览器扩展任何成员）；f7-s2 未修，只登记。
