import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart' show PrefsCore;
import 'package:fushi_engine/media/media_pref_keys.dart'
    show
        dbSourcePrefKey,
        kReaderSourcePersistedKey,
        kShortcutBindingsPrefShortKey;
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

const String _prefKey = kShortcutBindingsPrefShortKey;

/// 快捷键绑定快照在偏好里的完整键（阅读器来源命名空间下的应用级键，同
/// `ReaderFushiSource.getPreference(key: 'shortcut_bindings_json')` 读的那一行）。
final String kShortcutBindingsPrefKey = dbSourcePrefKey(
  kReaderSourcePersistedKey,
  _prefKey,
);

/// 从已装载的偏好 [prefs] 装 [registry]：注册表是这条偏好的派生缓存，宿主在交出已装载的
/// 偏好时同步装它（`AppModel._adoptLoadedPrefs`），切 Profile 由 `shortcuts.registry`
/// 镜像重放。[prefs] 没装载就抛 `PrefsNotLoadedError`（BUG-207：不会读到空缓存、回落
/// 默认、再把默认写回盖掉用户快照）。
void loadShortcutRegistry(
  FushiShortcutRegistry registry,
  PrefsCore prefs,
  TargetPlatform platform,
) {
  final Object? json = prefs.getUntyped(kShortcutBindingsPrefKey);
  // Both branches reset to platform defaults first and notify listeners, so a
  // reload (e.g. on profile switch) fully swaps bindings and refreshes any open
  // settings UI.
  if (json is String) {
    registry.loadFromJsonString(json, platform);
  } else {
    registry.resetToDefaults(platform);
  }
}

/// 把 [registry] 写回 [prefs]（与 [loadShortcutRegistry] 同一个 [PrefsCore]、同一个键）。
///
/// 只依赖偏好核心：本文件被 AppModel / 设置页 / 操作目录共同 import，不经
/// `ReaderFushiSource` 写（那会把快捷键偏好这一底层件拖进 import 大环，
/// `import_cycle_guard_test.dart`）。
Future<void> saveShortcutRegistry(
  FushiShortcutRegistry registry,
  PrefsCore prefs,
) => prefs.setEncoded(kShortcutBindingsPrefKey, registry.toJsonString());
