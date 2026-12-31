import 'package:shared_preferences/shared_preferences.dart';

import 'anki_settings_store.dart';

/// 存量 SharedPreferences 键与它们的只读视图。
///
/// 旧字面量只允许活在这里（W2-7 迁移输入）；[readLegacyJson] **只读不写**，
/// 供 app 把 SP 旧值一次性搬进新存储时用——那条路径可能跑在 `:popup` 进程里，
/// 绝不能在那里改写 / 删除 SP（Android 整文件写回会盖掉主进程的值）。
abstract final class AnkiSettingsSharedPreferencesKeys {
  /// 当前 SP 键。
  static const String settingsKey = 'fushi_anki_settings';

  /// Hibiki 时代的旧键：载入期搬到 [settingsKey] 后删除。
  static const String legacySettingsKey = 'hoshi_anki_settings';

  /// 只读取 SP 里现存的设置串（新键优先，否则旧键），不做任何写入。
  static String? readLegacyJson(SharedPreferences prefs) =>
      prefs.getString(settingsKey) ?? prefs.getString(legacySettingsKey);
}

/// SharedPreferences 实现（行为与迁移前完全一致，含 W2-7 旧键搬移）。
class SharedPreferencesAnkiSettingsStore implements AnkiSettingsStore {
  const SharedPreferencesAnkiSettingsStore();

  @override
  Future<String?> read() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString(
      AnkiSettingsSharedPreferencesKeys.settingsKey,
    );
    if (raw != null) return raw;
    final String? legacy = prefs.getString(
      AnkiSettingsSharedPreferencesKeys.legacySettingsKey,
    );
    if (legacy == null) return null;
    await prefs.setString(
      AnkiSettingsSharedPreferencesKeys.settingsKey,
      legacy,
    );
    await prefs.remove(AnkiSettingsSharedPreferencesKeys.legacySettingsKey);
    return legacy;
  }

  @override
  Future<void> write(String json) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final bool saved = await prefs.setString(
      AnkiSettingsSharedPreferencesKeys.settingsKey,
      json,
    );
    if (!saved) {
      throw StateError('Failed to persist Anki settings.');
    }
  }
}
