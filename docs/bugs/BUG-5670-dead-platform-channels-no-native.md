## BUG-5670 · dead-platform-channels-no-native
- **报告**：2026-12-01（架构重构 Q3 盘点平台通道时发现）
- **真实性**：✅ 真问题。盘点时有三条 app 通道两头对不上：
  - `app.fushi.reader/floating_overlay`：只有 `fushi/lib/floating_dict_main.dart` 的 `floatingDictMain` 入口在用，而没有任何原生代码拉起这个入口（Android 悬浮词典走 `FloatingDictService` + `PopupEngineHolder`），整条入口、它的 `FloatingDictApp` / `FloatingDictPage` 与 `FloatingDictService` 里从没被用来造引擎的 `FlutterEngineGroup` 都是死代码。
  - `app.fushi.reader/immersion_capture`：`fushi/lib/src/mining/immersion_capture_channel.dart` 的 `capture` 在所有平台都撞 `MissingPluginException`，降级为截图卡（TODO-1000 第二层 B 的原生侧从未实现）。清单如实登记为 `platforms: []`。
  - `app.fushi.reader/cloudflare_proxy_browser`：反向——iOS / macOS 原生侧 `fushi/apple/FushiChallengeBrowser.swift` 还在注册，但 Dart 调用方随 Aidoku 移除（31680352e6）一起删掉了，清单条目在 Dart 侧无人使用（守卫 `knownDead` 白名单豁免）。
- **[ ] ① 部分修复** — `floating_overlay`：已删（arch/platform-channels）：`floating_dict_main.dart`、`floating_dict_page.dart`、清单条目与 `FloatingDictService.initEngineGroup`，无行为变化。仍待定：`immersion_capture` 要么补 Windows 原生侧，要么删掉 Dart 半边与调用点（功能取舍，需拍板）；`cloudflare_proxy_browser` 的 Apple 原生侧随之删除或重新接上 Dart 调用方。
- **[ ] ② 未加自动化测试** — 清单守卫 `platform_channel_manifest_guard_test.dart` 已要求「声明的平台都有原生侧」「每条 Dart 条目都有人用」「Android 每个自建引擎都经生成的绑定入口」；剩下两条修掉时同步改清单的 `platforms` 并从 `knownDead` 移除。
- **备注**：
