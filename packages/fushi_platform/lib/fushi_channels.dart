/// App 自有平台通道的 Dart 契约（唯一源：`fushi/tool/platform_channels/manifest.dart`）。
///
/// 通道常量由 `fushi/tool/gen_platform_channels.dart` 生成进本包，app 与第一方包
/// （如 `fushi_anki`）都从这里取，不各自手写通道名。本库与设计系统无关（纯平台边界）。
library;

export 'src/channels/channel_constants.dart';
