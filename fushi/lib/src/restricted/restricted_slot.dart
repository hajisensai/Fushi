import 'package:flutter/foundation.dart' show visibleForTesting;

/// 一项商店受限能力的登记槽：公共代码只持有接口 [T]，实现由 `src/restricted/full/` 在启动
/// 时装进来。iOS 的根库不 import 那个目录，槽永远是空的，实现也不在二进制里。
///
/// 与 `StoreRestrictedCapability` 的分工：那边是「这个平台该不该有」的判据，决定界面；
/// 这里决定代码在不在包里。界面先问判据，过了门再取 [required]。
///
/// 进程内每个 isolate 各有一份：除主入口外，自己起引擎的入口（`popup_main.dart` 等）要用到
/// 受限能力时各自调 `installRestrictedFeatures()`。
final class RestrictedSlot<T extends Object> {
  RestrictedSlot(this.name);

  /// 出错信息里用的名字。
  final String name;

  T? _implementation;

  /// 装进来的实现；本构建不带这项能力时为 null。
  T? get orNull => _implementation;

  /// 本构建带不带这项能力的实现。
  bool get isInstalled => _implementation != null;

  /// 过了合规门之后取实现。没装就是装配错了，直接抛。
  T get required =>
      _implementation ??
      (throw StateError('restricted feature "$name" is not in this build'));

  /// 装配（重复装以最后一次为准：测试会换替身）。
  void install(T implementation) => _implementation = implementation;

  /// 测试用：清空槽，模拟不带这项能力的构建（iOS）。
  @visibleForTesting
  void debugUninstall() => _implementation = null;
}
