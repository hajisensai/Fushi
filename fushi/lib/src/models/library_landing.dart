import 'dart:async';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';

export 'package:fushi/src/prefs/app_pref_keys.dart' show LibraryLanding;

/// 深链、打开导入、退出工作台不走手选入口。未挂载偏好仓库时仍使用原始入口。
class LibrarySectionHistory {
  static PreferencesRepository? _prefs;
  static void bind(PreferencesRepository prefs) {
    _prefs = prefs;
  }

  static T restore<T extends Enum>(
    LibraryLanding landing,
    List<T> choices,
    T fallback,
  ) {
    final String? saved = _prefs?.get(landing.key);
    return choices.where((T item) => item.name == saved).firstOrNull ??
        fallback;
  }

  static void remember(LibraryLanding landing, Enum section) {
    unawaited(_prefs?.set(landing.key, section.name));
  }
}
