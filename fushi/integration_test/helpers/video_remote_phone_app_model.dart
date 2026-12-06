import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import '../../test/helpers/test_platform_services.dart';
import '../../test/helpers/memory_prefs.dart';
import '../../test/helpers/noop_search_history.dart';
import '../../test/helpers/fake_dictionary_lookup.dart';
import '../../test/helpers/fixed_popup_dictionary_entry.dart';

/// 手机字幕遥控器 itest 用的 AppModel：只补查词弹框渲染要读的偏好。遥控页的查词
/// 只问已配对电脑，本机词典一次都不该被查——[localSearches] 用来断言这一点。
class VideoRemotePhoneAppModel extends AppModel {
  VideoRemotePhoneAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _VideoRemotePhoneAppModelTheme();
  }

  int localSearches = 0;

  @override
  int get maximumTerms => 10;
  @override
  List<String> get enabledAudioSources => const <String>[];
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];
  @override
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      FixedPopupDictionaryEntry(this);
  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}
  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    fakeLookup,
  );

  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    localSearches++;
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _VideoRemotePhoneAppModelPrefs
            ? prefsRepo
            : _VideoRemotePhoneAppModelPrefs(prefsRepo),
      );

  @override
  late final DictionaryRepository dictRepo = _VideoRemotePhoneAppModelDict();
}

/// [VideoRemotePhoneAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _VideoRemotePhoneAppModelPrefs extends PreferencesRepository {
  _VideoRemotePhoneAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 360;

  @override
  double get popupMaxHeight => 360;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;

  @override
  double get dictionaryFontSize => 16;

  @override
  double get popupWheelSpeed => 1.0;

  @override
  bool get popupInstantScroll => false;

  @override
  double get popupInstantScrollWheelStep => 0.5;

  @override
  double get popupInstantScrollTouchStep => 0.25;

  @override
  bool get compactGlossaries => false;

  @override
  bool get deduplicatePitchAccents => false;

  @override
  bool get harmonicFrequency => false;

  @override
  bool get showExpressionTags => false;

  @override
  bool get collapseDictionaries => false;

  @override
  Map<String, String> get customDictCSS => const <String, String>{};

  @override
  String get globalDictCSS => '';
}

/// [VideoRemotePhoneAppModel] 覆写的 [ThemeNotifier] 成员。
class _VideoRemotePhoneAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

/// [VideoRemotePhoneAppModel] 覆写的 [DictionaryRepository] 成员。
class _VideoRemotePhoneAppModelDict extends Fake
    implements DictionaryRepository {
  @override
  List<Dictionary> get dictionaries => const <Dictionary>[];
}
