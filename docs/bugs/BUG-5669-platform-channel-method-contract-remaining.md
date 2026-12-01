## BUG-5669 · platform-channel-method-contract-remaining
- **报告**：2026-12-01（架构重构 Q3 platform-channel-no-contract 的遗留部分）
- **真实性**：✅ 真缺口。平台通道清单 `fushi/tool/platform_channels/manifest.dart` 已是通道名、平台、Android 引擎矩阵的唯一源（arch/platform-channels），但还有三块没收进来：
  1. **方法级契约**：69 条 MethodChannel 里只有 `tts` / `lookup_ime` / `windows_ime_guard` 登记了方法（含每个方法在哪些平台有原生侧），其余 66 条的方法名仍是 Dart `invokeMethod('…')` 与原生 `case "…"` / `call.method_name() == "…"` 两头手写，拼错只能运行期撞 `MissingPluginException` / `notImplemented`。最大的一块是 `app.fushi/window`：`fushi/windows/runner/flutter_window.cpp` `FlutterWindow::OnCreate` 里 `caption_channel_` 的 if 链（约 15 个方法）、`macos/Runner/AppDelegate.swift` 的 window 通道、以及 Dart 侧 `window_caption_channel.dart` 收的原生回调（click / hover / leave / press / release）。
  2. **非 Android 的引擎注册矩阵**：Android 四种引擎已由生成的 `FushiEngineChannels.<Engine>Engine` 接口在编译期约束；iOS / macOS 的 `AppDelegate`（BUG-2075 那类强转失败跳过注册）、Windows `FlutterWindow` 与悬浮歌词 / 台词浮窗的多引擎、Linux `my_application.cc` 还是手写注册，没有「该引擎缺通道就编译不过」的生成接口。
  3. **调用点的 `MissingPluginException` 兜底**：上面三条通道已改成按生成的 `FushiChannelMethod.isSupported` 判平台、不再 catch；其余 app 通道调用点上「平台没实现就吞」的 catch 要随方法登记一起换成 `isSupported`（第三方插件的兜底保留）。
- **[ ] ① 未修复** — 做法：按通道逐条在清单里登记 `methods`（`ChannelMethod(name, platforms:, fromNative:)`），原生分发与 Dart 调用改用生成常量；`flutter_window.cpp` 的 if 链换成生成的方法常量（下一步可生成分发表）；给 Apple / Windows / Linux 生成与 Android 同构的引擎绑定接口（Swift protocol / C++ 纯虚类），runner 入口只调一处。
- **[ ] ② 未加自动化测试** — 已有守卫 `fushi/test/platform/platform_channel_manifest_guard_test.dart` 的「方法级契约棘轮」（`kWithoutMethodContract = 66`，只许减）与「登记了的方法各平台原生侧都引用生成常量」会随迁移自动收紧；每迁一条把棘轮数调小。
- **备注**：Swift / Windows / Linux 改动需各自 CI 构建验证（本机只能编 Windows）。
