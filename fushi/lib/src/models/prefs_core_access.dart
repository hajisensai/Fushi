/// app 侧取 [PrefsCore] 的唯一入口（架构重构 F2）。
///
/// 偏好的进程内缓存只有连接上的那一份（[FushiDatabase.prefsCore]）；app 里它还要叠上作品级
/// 配置会话（[WorkProfileScope]）。偏好仓库、主题、媒体源、阅读器设置都经 [appPrefsCore]
/// 取同一个实例，所以它们读到的永远是同一份生效值，没有各自的整表副本可以过期。
library;

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/profile/work_profile_scope.dart';

/// [db] 这条连接的偏好缓存，已挂上作品级配置叠加层（幂等）。
PrefsCore appPrefsCore(FushiDatabase db) {
  final PrefsCore core = db.prefsCore;
  if (core.overlay == null && !core.isDisposed) {
    core
      ..attachOverlay(WorkProfileScope.instance)
      ..addSnapshotListener(_publishSnapshotReplaced);
  }
  return core;
}

final Map<PrefsSnapshotCause, ValueNotifier<int>> _snapshotEpochs =
    <PrefsSnapshotCause, ValueNotifier<int>>{
      for (final PrefsSnapshotCause cause in PrefsSnapshotCause.values)
        cause: ValueNotifier<int>(0),
    };

void _publishSnapshotReplaced(PrefsSnapshotReplaced event) =>
    _snapshotEpochs[event.cause]!.value++;

/// 本进程里来源为 [cause] 的「偏好快照替换」发生过几次。没有 ref、也够不着连接的进程级
/// 消费方（Riverpod 侧的 `prefsSnapshotEpochProvider`）订阅它，不必认识 `AppModel`。
ValueListenable<int> prefsSnapshotEpoch(PrefsSnapshotCause cause) =>
    _snapshotEpochs[cause]!;

/// `AppModel` 自己的可变状态（不在偏好表里的）在 [StateKeyListenable] 里的键前缀。
const String kAppModelStateKeyPrefix = 'AppModel.';

/// 说得出自己跟着哪些状态键通知的 [Listenable]。挂着它的 `ListenableBuilder` /
/// `ValueListenableBuilder` 算订了这些键（`app_state_read_audit.dart`）。
abstract interface class StateKeyListenable {
  /// [key] 变了会不会通知。
  bool listensTo(String key);
}

/// 一个偏好键生效值的 [ValueListenable]：只在这个键的生效值变了时通知（单键写入、整表
/// 重载、作品叠加层进出都算）。给 `ValueListenableBuilder` / `ListenableBuilder` 用；
/// Riverpod 侧用 `prefProvider`。
final class PrefValueListenable<T>
    implements ValueListenable<T>, StateKeyListenable {
  /// [core] 上 [key] 的生效值。
  const PrefValueListenable(this._core, this._key);

  final PrefsCore _core;
  final PrefKey<T> _key;

  @override
  T get value => _core.get(_key);

  @override
  bool listensTo(String key) => key == _key.name;

  @override
  void addListener(VoidCallback listener) =>
      _core.addKeyListener(_key.name, listener);

  @override
  void removeListener(VoidCallback listener) =>
      _core.removeKeyListener(_key.name, listener);
}

/// 一组偏好键里任何一个的生效值变了就通知的 [Listenable]（一个逻辑设置由多个键承载时）。
final class PrefKeysListenable implements Listenable, StateKeyListenable {
  /// [core] 上 [keys] 这些键。
  const PrefKeysListenable(this._core, this._keys);

  final PrefsCore _core;
  final Set<String> _keys;

  @override
  bool listensTo(String key) => _keys.contains(key);

  @override
  void addListener(VoidCallback listener) {
    for (final String key in _keys) {
      _core.addKeyListener(key, listener);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    for (final String key in _keys) {
      _core.removeKeyListener(key, listener);
    }
  }
}
