import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 有原生实现的平台（与通道清单 `tool/platform_channels/manifest.dart` 的
/// `ChannelPlatform` 一一对应）。
enum FushiChannelPlatform { android, ios, macos, windows, linux }

/// 当前进程所在、有原生 runner 的平台；web、其它平台与 [debugNoNativeChannelHost]
/// 下为 null。
FushiChannelPlatform? get currentFushiChannelPlatform {
  final FushiChannelPlatform? override = debugFushiChannelPlatformOverride;
  if (override != null) return override;
  if (kIsWeb || debugNoNativeChannelHost) return null;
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

/// 进程里没有原生 runner（`flutter test` 的宿主）：没被 [debugFushiChannelPlatformOverride]
/// 钉住时，清单派生的 `isSupported` 一律答「不支持」，与开发机是哪个系统无关。
@visibleForTesting
bool debugNoNativeChannelHost = false;

/// 清单里声明、但还没登记方法的一条 MethodChannel：带着「哪些平台有原生实现」。
///
/// 调用方按 [isSupported] 判断平台是否实现，而不是先发调用再 catch
/// `MissingPluginException`。登记了方法的通道是 [FushiContractChannel]（守卫里的
/// 棘轮只许本类的条目减少）。本类与设计系统无关（纯平台边界）。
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
/// 每条登记了方法的通道生成一个私有构造的子类（`Fushi<X>Method`），只有生成的常量
/// 能当它的实例：[FushiContractChannel] 因此收不到清单外的方法。
abstract class FushiChannelMethod {
  const FushiChannelMethod(
    this.name, {
    required this.platforms,
    this.fromNative = false,
  });

  /// wire 上的方法名。
  final String name;

  /// 哪些平台的原生侧实现了它（[fromNative] 时：哪些平台的原生侧会发它）。
  final Set<FushiChannelPlatform> platforms;

  /// 原生发给 Dart 的回调（Dart 侧经 [FushiContractChannel.setNativeCallHandler] 收）。
  final bool fromNative;

  /// 当前平台的原生侧实现了它。调用方先问这个，不支持的平台不发调用。
  bool get isSupported => platforms.contains(currentFushiChannelPlatform);

  @override
  String toString() => name;
}

/// 调了当前平台原生侧没实现的方法：调用方漏了 [FushiChannelMethod.isSupported] 判断。
///
/// 这是调用方的编程错误，不是运行期的平台状况，所以是 [Error] 而不是 Exception：
/// 不该被 catch 吞掉。
class FushiChannelUnsupportedError extends UnsupportedError {
  FushiChannelUnsupportedError(String channel, FushiChannelMethod method)
    : super(
        '$channel.${method.name} 在 '
        '${currentFushiChannelPlatform?.name ?? 'web'} 上没有原生实现'
        '（清单只登记了 ${method.platforms.map((FushiChannelPlatform p) => p.name).join(', ')}；'
        '调用前先问 isSupported）',
      );
}

/// 登记了方法级契约的通道（唯一源：通道清单）。
///
/// 只收本通道生成的方法常量 [M]，没有裸字符串的 `invokeMethod`：方法名拼错 / 清单外
/// 的方法编译不过；[invoke] 先查方法的 [FushiChannelMethod.isSupported]，当前平台没有
/// 原生实现就抛 [FushiChannelUnsupportedError]，不发调用、不靠 `MissingPluginException`
/// 兜底。原生回调经 [setNativeCallHandler] 按清单分发。本类与设计系统无关（纯平台边界）。
class FushiContractChannel<M extends FushiChannelMethod> {
  const FushiContractChannel(
    this.name, {
    required this.platforms,
    required this.methods,
  });

  /// 通道全名。
  final String name;

  /// 有原生实现的平台。
  final Set<FushiChannelPlatform> platforms;

  /// 清单登记的全部方法。
  final List<M> methods;

  /// 当前平台有原生实现（至少一部分方法）。
  bool get isSupported => platforms.contains(currentFushiChannelPlatform);

  MethodChannel get _channel => MethodChannel(name);

  /// 测试里给 `setMockMethodCallHandler` / `handlePlatformMessage` 用的底层通道。
  @visibleForTesting
  MethodChannel get debugMethodChannel => _channel;

  /// 调原生侧的 [method]。当前平台没有实现时抛 [FushiChannelUnsupportedError]。
  Future<T?> invoke<T>(M method, [Object? arguments]) {
    assert(!method.fromNative, '$name.${method.name} 是原生发给 Dart 的回调');
    if (!method.isSupported) {
      throw FushiChannelUnsupportedError(name, method);
    }
    return _channel.invokeMethod<T>(method.name, arguments);
  }

  /// 收原生发来的回调：只分发清单里标了 `fromNative` 的方法，其余回
  /// `MissingPluginException`（原生侧收到 notImplemented）。传 null 撤掉。
  void setNativeCallHandler(
    Future<Object?> Function(M method, Object? arguments)? handler,
  ) {
    if (handler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((MethodCall call) async {
      for (final M m in methods) {
        if (m.fromNative && m.name == call.method) {
          return handler(m, call.arguments);
        }
      }
      throw MissingPluginException('$name.${call.method} 不在通道清单里');
    });
  }
}
