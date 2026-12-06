import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show DictionaryUpdateInterval;
import '../helpers/reader_engine_sources.dart';

FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

String _read(String relPath, {List<String> engine = const <String>[]}) =>
    readReaderSources(dart: <String>[relPath], engine: engine);

void main() {
  group('TODO-861① paragraph spacing persistence (ReaderSettings)', () {
    test('默认 0、写穿读回', () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final ReaderSettings s = ReaderSettings(db);
      await s.refreshFromDb();
      expect(s.paragraphSpacing, 0);
      await s.setParagraphSpacing(1.4);
      expect(s.paragraphSpacing, 1.4);
    });
  });

  group('TODO-861④ blur images persistence (ReaderSettings)', () {
    test('默认 false、写穿读回', () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final ReaderSettings s = ReaderSettings(db);
      await s.refreshFromDb();
      expect(s.blurImages, isFalse);
      await s.setBlurImages(true);
      expect(s.blurImages, isTrue);
    });
  });

  group(
    'TODO-861② scanNonJapaneseText persistence (PreferencesRepository)',
    () {
      late FushiDatabase db;
      late PreferencesRepository repo;

      setUp(() async {
        db = _testDb();
        repo = PreferencesRepository(db);
        await repo.loadFromDb();
      });
      tearDown(() async {
        repo.dispose();
        await db.close();
      });

      test('默认 true（向后兼容，不破坏现有查词）', () {
        expect(repo.scanNonJapaneseText, isTrue);
      });

      test('设 false 写穿读回', () async {
        await repo.setScanNonJapaneseText(false);
        expect(repo.scanNonJapaneseText, isFalse);
      });
    },
  );

  group('TODO-861③ dictionary auto-update prefs (PreferencesRepository)', () {
    late FushiDatabase db;
    late PreferencesRepository repo;

    setUp(() async {
      db = _testDb();
      repo = PreferencesRepository(db);
      await repo.loadFromDb();
    });
    tearDown(() async {
      repo.dispose();
      await db.close();
    });

    test('autoUpdateDictionaries 默认 false（opt-in，向后兼容，不在升级后静默联网）', () {
      expect(repo.autoUpdateDictionaries, isFalse);
    });

    test('设 true 写穿读回', () async {
      await repo.setAutoUpdateDictionaries(true);
      expect(repo.autoUpdateDictionaries, isTrue);
    });

    test('interval 默认 weekly', () {
      expect(repo.dictionaryUpdateInterval, DictionaryUpdateInterval.weekly);
    });

    test('lastDictionaryUpdateAt 默认 null（从未）、写穿读回', () async {
      expect(repo.lastDictionaryUpdateAt, isNull);
      final DateTime when = DateTime(2026, 6, 28, 9, 30);
      await repo.setLastDictionaryUpdateAt(when);
      expect(repo.lastDictionaryUpdateAt, when);
    });

    test('interval 写穿读回', () async {
      await repo.setDictionaryUpdateInterval(DictionaryUpdateInterval.daily);
      expect(repo.dictionaryUpdateInterval, DictionaryUpdateInterval.daily);
    });
  });

  // ── 源码守卫：防回退 ────────────────────────────────────────────────
  group('TODO-861 source guards', () {
    test('② webview.part 不再硬编码 scanNonJapaneseText = true', () {
      final String src = _read(
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        engine: const <String>['install', 'wheel_paged'],
      );
      expect(
        src,
        isNot(contains('window.scanNonJapaneseText = true;')),
        reason: '注入端必须读 pref，不能回退硬编码 true',
      );
      expect(
        src,
        contains(r'window.scanNonJapaneseText = C.scanNonJapaneseText;'),
      );
    });

    test('② selection 消费端仍含 scanNonJapaneseText === false 分支', () {
      final String src = _read(
        'lib/src/reader/reader_selection_scripts.dart',
        engine: const <String>['selection', 'long_press_drag'],
      );
      expect(src, contains('scanNonJapaneseText === false'));
    });

    test('④ pagination 脚本 blurImages 时给大图加 blurred 类', () {
      final String src = _read(
        'lib/src/reader/reader_pagination_scripts.dart',
        engine: const <String>['core', 'mode_paginated', 'mode_continuous'],
      );
      expect(src, contains('_fushiBlurImage'));
      expect(src, contains("element.classList.add('blurred')"));
    });

    test('④ 点击派发处含「blurred 优先揭开吞放大」分支（防双触发）', () {
      final String src = _read(
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        engine: const <String>['install', 'wheel_paged'],
      );
      expect(src, contains('_fushiRevealBlurredImage'));
    });

    test('④ 长按 onImageLongPress 前也先 _fushiRevealBlurredImage（揭开优先一致）', () {
      final String src = _read(
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        engine: const <String>['install', 'wheel_paged'],
      );
      // 长按定时器体内：必须在调用 onImageLongPress 之前先尝试揭开仍 blurred 的图。
      final int revealIdx = src.indexOf(
        'if (_fushiRevealBlurredImage(pressEl)) return;',
      );
      final int longPressIdx = src.indexOf(
        "window.fushiBridge.emit('onImageLongPress', imgUrl);",
      );
      expect(revealIdx, isNonNegative, reason: '长按分支必须先尝试揭开 blurred 图');
      expect(longPressIdx, isNonNegative);
      expect(
        revealIdx,
        lessThan(longPressIdx),
        reason: '揭开必须在 onImageLongPress 之前（揭开优先）',
      );
    });
  });
}
