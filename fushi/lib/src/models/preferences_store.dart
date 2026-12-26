/// 偏好仓库的底层存取契约（#5573：拆分 `PreferencesRepository` 的共用基础）。
///
/// 进程内偏好缓存、叠加层（`WorkProfileScope`）、编解码、只读视图拦截与整仓通知广播
/// 只收口在一处（`PrefsCore` + `PreferencesRepository`）。拆出的各域偏好仓库
/// （如 `MusicPreferences`）只持有 [PreferencesStore]，不各自维护偏好副本，也不反向
/// 依赖庞大的 `PreferencesRepository`。
library;

import 'package:flutter/foundation.dart' show Listenable, ValueListenable;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

export 'package:fushi_engine/foundation/pref_store.dart'
    show DurablePrefStore, PrefStore, TypedPrefRead;

/// 域偏好仓库共用的低层存取接口。
abstract interface class PreferencesStore implements PrefStore, Listenable {
  /// 本连接唯一的偏好缓存（只读视图 = 该快照上的固定实例）。
  PrefsCore get core;

  /// 是否为只读配置视图（写入方法一律抛 [InvariantError]）。
  bool get isReadOnlySnapshot;

  /// 类型化读（[PrefKey] 自带类型、默认值与编解码）。
  T get<T>(PrefKey<T> key);

  /// 类型化写；只通知订阅了 [key] 的消费方，不做全局广播。
  Future<void> set<T>(PrefKey<T> key, T value);

  /// [key] 生效值的精确订阅（单键写入 / 整表重载 / 作品叠加层进出，值变了才通知）。
  ValueListenable<T> listenable<T>(PrefKey<T> key);

  /// 多键单事务写入。
  Future<void> setPrefs(Map<String, dynamic> values);

  /// 删除 [key] 对应的行（缓存与数据库），使其回到「从未设置」状态。
  Future<void> removePref(String key);

  /// [key] 是否存在已存行。
  @rawPrefAccess
  bool containsKey(String key);

  /// 写完偏好后通知整仓监听者。
  void notifyPreferenceListeners();
}
