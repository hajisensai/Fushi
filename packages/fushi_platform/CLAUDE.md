[根目录](../../CLAUDE.md) > [packages](../) > **fushi_platform**

# fushi_platform

## 模块职责

平台服务抽象模块：定义 TTS 引擎、平台集成和存储路径的跨平台抽象接口。纯 Flutter 依赖，无原生代码。

## 入口与启动

- 库入口：`lib/fushi_platform.dart`
- 无独立启动流程，由主应用注入具体实现。

## 对外接口

- `TtsEngine` (`lib/src/tts_engine.dart`) -- TTS 文字转语音抽象。
- `PlatformIntegration` (`lib/src/platform_integration.dart`) -- 平台集成抽象。
- `StoragePaths` (`lib/src/storage_paths.dart`) -- 存储路径抽象。

## 平台通道契约（`lib/fushi_channels.dart`）

- `src/channels/fushi_channel.dart`：通道运行期类型（`FushiChannelPlatform`、`FushiAndroidEngine`、`FushiMethodChannel`、`FushiContractChannel` 等）。
- `src/channels/channel_constants.dart`：**生成物**（`FushiChannels`、各通道方法常量），唯一源是 `fushi/tool/platform_channels/manifest.dart`，在 `fushi/` 下跑 `dart tool/gen_platform_channels.dart` 重生成，不手改。
- app 与第一方包（如 `fushi_anki`）一律从 `package:fushi_platform/fushi_channels.dart` 取通道，不手写通道名；守卫 `fushi/test/platform/platform_channel_manifest_guard_test.dart` 扫 `packages/` 下全部第一方包。

## 关键依赖与配置

- 仅依赖 `flutter` SDK，零第三方依赖。
- 设计为纯抽象层，具体实现在主应用或平台 plugin 中。

## 测试与质量

- 无独立测试。纯抽象接口，通过主应用集成测试验证。

## 相关文件清单

- `lib/fushi_platform.dart` -- 库入口
- `lib/src/tts_engine.dart` -- TTS 抽象
- `lib/src/platform_integration.dart` -- 平台集成抽象
- `lib/src/storage_paths.dart` -- 存储路径抽象

## 变更记录 (Changelog)

- 2026-05-23: 初始文档生成。
