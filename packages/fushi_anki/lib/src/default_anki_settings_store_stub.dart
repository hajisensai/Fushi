import 'anki_settings_store.dart';

/// 纯 Dart 宿主（无头服务端）没有 SharedPreferences：不传 `settingsStore` 就构造仓库是装配错误，
/// 读写时直接报出来，不静默用一份空设置。
AnkiSettingsStore createDefaultAnkiSettingsStore() =>
    const _UnconfiguredAnkiSettingsStore();

class _UnconfiguredAnkiSettingsStore implements AnkiSettingsStore {
  const _UnconfiguredAnkiSettingsStore();

  static Never _missing() => throw StateError(
    'No default AnkiSettingsStore on this host: pass settingsStore explicitly.',
  );

  @override
  Future<String?> read() async => _missing();

  @override
  Future<void> write(String json) async => _missing();
}
