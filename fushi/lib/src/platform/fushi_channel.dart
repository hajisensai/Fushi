import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 有原生实现的平台（与通道清单 `tool/platform_channels/manifest.dart` 的
/// `ChannelPlatform` 一一对应）。
enum FushiChannelPlatform { android, ios, macos, windows, linux }

/// 当前进程所在的平台；web 与其它平台为 null。
FushiChannelPlatform? get currentFushiChannelPlatform {
  final FushiChannelPlatform? override = debugFushiChannelPlatformOverride;
  if (override != null) return override;
  if (kIsWeb) return null;
  if (Platform.isAndroid) return FushiChannelPlatform.android;
  if (Platform.isIOS) return FushiChannelPlatform.ios;
  if (Platform.isMacOS) return FushiChannelPlatform.macos;
  if (Platform.isWindows) return FushiChannelPlatform.windows;
  if (Platform.isLinux) return FushiChannelPlatform.linux;
  return null;
}

/// 测试里改写 [currentFushiChannelPlatform]。
@visibleForTesting
FushiChannelPlatform? debugFushiChannelPlatformOverride;

/// 清单里声明的一条 MethodChannel：带着「哪些平台有原生实现」。
///
/// 调用方按 [isSupported] 判断平台是否实现，而不是先发调用再 catch
/// `MissingPluginException`。本类与设计系统无关（纯平台边界）。
class FushiMethodChannel extends MethodChannel {
  const FushiMethodChannel(super.name, {required this.platforms});

  /// 有原生实现的平台。
  final Set<FushiChannelPlatform> platforms;

  /// 当前平台有原生实现。
  bool get isSupported => platforms.contains(currentFushiChannelPlatform);
}

/// 清单里声明的一条 EventChannel，语义同 [FushiMethodChannel]。
class FushiEventChannel extends EventChannel {
  const FushiEventChannel(super.name, {required this.platforms});

  final Set<FushiChannelPlatform> platforms;

  bool get isSupported => platforms.contains(currentFushiChannelPlatform);
}

/// 清单里登记的一个通道方法：带着「哪些平台的原生侧实现了它」。
///
/// 调用方先问 [isSupported]，不支持的平台不发调用，而不是发了再 catch
/// `MissingPluginException`。
class FushiChannelMethod {
  const FushiChannelMethod(this.name, {required this.platforms});

  /// wire 上的方法名。
  final String name;

  final Set<FushiChannelPlatform> platforms;

  bool get isSupported => platforms.contains(currentFushiChannelPlatform);
}
