## BUG-5670 · dead-platform-channels-no-native
- **报告**：2026-12-01（架构重构 Q3 盘点平台通道时发现）
- **真实性**：✅ 真问题。两条 app 通道在任何平台都没有原生侧，平台通道清单里如实登记为 `platforms: []`（`fushi/tool/platform_channels/manifest.dart` 的 `floatingOverlay` / `immersionCapture`）：
  - `app.fushi.reader/floating_overlay`：只有 `fushi/lib/floating_dict_main.dart:22` 的 `floatingDictMain` 入口在用，而没有任何原生代码拉起这个入口（Android 悬浮词典走 `FloatingDictService` + `PopupEngineHolder`），整条入口是死代码。
  - `app.fushi.reader/immersion_capture`：`fushi/lib/src/mining/immersion_capture_channel.dart` 的 `capture` 在所有平台都撞 `MissingPluginException`，降级为截图卡（TODO-1000 第二层 B 的原生侧从未实现）。
  - `app.fushi.reader/cloudflare_proxy_browser`：反向——iOS / macOS 原生侧 `fushi/apple/FushiChallengeBrowser.swift` 还在注册，但 Dart 调用方随 Aidoku 移除（31680352e6）一起删掉了，清单条目在 Dart 侧无人使用（守卫 `_knownDead` 白名单豁免）。
- **[ ] ① 未修复** — 待定：`floatingDictMain` 入口与 `FloatingDictApp` 删除（无行为变化）；`immersion_capture` 要么补 Windows 原生侧，要么删掉 Dart 半边与调用点（功能取舍，需拍板）。
- **[ ] ② 未加自动化测试** — 清单守卫 `platform_channel_manifest_guard_test.dart` 已要求「声明的平台都有原生引用」，两条通道补上原生侧时必须同步改清单的 `platforms`。
- **备注**：
