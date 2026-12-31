import 'anki_settings_store.dart';
import 'shared_preferences_anki_settings_store.dart';

/// Flutter 宿主（app 与 flutter_test）没装配设置存储时用 SharedPreferences。
///
/// 只经 `base_anki_repository.dart` 的 `if (dart.library.ui)` 条件 import 选中，纯 Dart 宿主不会编进来。
AnkiSettingsStore createDefaultAnkiSettingsStore() =>
    const SharedPreferencesAnkiSettingsStore();
