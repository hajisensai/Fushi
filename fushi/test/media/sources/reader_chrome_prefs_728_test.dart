import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/reader/reader_settings.dart';

/// TODO-728 持久化守卫：三项阅读器 chrome 偏好。
///  ② showBottomBarCue —— per-reader，默认 true。
/// （③ topProgressPosition / ① gamepadAutoimmersive 在各自提交追加 group。）
///
/// 复用 reader_fushi_source_test 的 per-reader 分层断言范式（同一 DB key，
/// ReaderSettings._set 用 value.toString() 编码 'true'，与 source.setPreference
/// 的 'b:true' 区分，坐实写经哪条路径）。
void main() {
  group('showBottomBarCue is per-reader (TODO-728②)', () {
    setUp(() {
      ReaderFushiSource.readerSettings = null;
    });
    tearDown(() {
      ReaderFushiSource.readerSettings = null;
    });

    test(
      'defaults to true and round-trips through the global source pref',
      () async {
        final db = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        MediaSource.setDatabase(db);

        final source = ReaderFushiSource.instance;
        await MediaSource.reloadSharedPreferences();

        // 默认 true = 现状（始终显示 cue）。
        expect(source.showBottomBarCue, isTrue);

        source.toggleShowBottomBarCue();
        await Future<void>.delayed(Duration.zero);
        expect(source.showBottomBarCue, isFalse);
        expect(
          await db.getPref('src:reader_fushi:show_bottom_bar_cue'),
          'b:false',
        );
      },
    );

    test(
      'reads/writes through ReaderSettings (per-reader) when open',
      () async {
        final db = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        MediaSource.setDatabase(db);

        final source = ReaderFushiSource.instance;
        await MediaSource.reloadSharedPreferences();

        final ReaderSettings perBook = ReaderSettings(db);
        await perBook.refreshFromDb();
        ReaderFushiSource.readerSettings = perBook;

        expect(source.showBottomBarCue, isTrue);

        source.toggleShowBottomBarCue();
        await Future<void>.delayed(Duration.zero);
        expect(perBook.showBottomBarCue, isFalse);
        expect(source.showBottomBarCue, isFalse);
        // 走 per-reader 分层：ReaderSettings._set 用 'false'（非 'b:false'）。
        expect(
          await db.getPref('src:reader_fushi:show_bottom_bar_cue'),
          'false',
        );
      },
    );

    test(
      'two ReaderSettings instances (two books) do not cross-contaminate',
      () async {
        // per-reader 隔离用两个独立 DB 模拟两本书各自的 profile 快照。
        final dbA = FushiDatabase.forTesting(NativeDatabase.memory());
        final dbB = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(dbA.close);
        addTearDown(dbB.close);

        final ReaderSettings bookA = ReaderSettings(dbA);
        final ReaderSettings bookB = ReaderSettings(dbB);
        await bookA.refreshFromDb();
        await bookB.refreshFromDb();

        // Book A 关闭 cue；Book B 不动（保持默认 true）。
        await bookA.toggleShowBottomBarCue();
        expect(bookA.showBottomBarCue, isFalse);
        expect(
          bookB.showBottomBarCue,
          isTrue,
          reason: 'per-reader pref must not leak across books',
        );
      },
    );
  });

  group('topProgressPosition is per-reader (TODO-728 3)', () {
    setUp(() {
      ReaderFushiSource.readerSettings = null;
    });
    tearDown(() {
      ReaderFushiSource.readerSettings = null;
    });

    test(
      'defaults to center and round-trips through the global source pref',
      () async {
        final db = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        MediaSource.setDatabase(db);

        final source = ReaderFushiSource.instance;
        await MediaSource.reloadSharedPreferences();

        expect(source.topProgressPosition, 'center');

        source.setTopProgressPosition('right');
        await Future<void>.delayed(Duration.zero);
        expect(source.topProgressPosition, 'right');
        expect(
          await db.getPref('src:reader_fushi:top_progress_position'),
          's:right',
        );
      },
    );

    test('an unknown stored value degrades to center', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      MediaSource.setDatabase(db);

      final source = ReaderFushiSource.instance;
      await MediaSource.reloadSharedPreferences();
      await db.setPref('src:reader_fushi:top_progress_position', 's:bottom');
      await MediaSource.reloadSharedPreferences();
      expect(source.topProgressPosition, 'center');
    });

    test(
      'reads/writes through ReaderSettings (per-reader) when open',
      () async {
        final db = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        MediaSource.setDatabase(db);

        final source = ReaderFushiSource.instance;
        await MediaSource.reloadSharedPreferences();

        final ReaderSettings perBook = ReaderSettings(db);
        await perBook.refreshFromDb();
        ReaderFushiSource.readerSettings = perBook;

        expect(source.topProgressPosition, 'center');

        source.setTopProgressPosition('left');
        await Future<void>.delayed(Duration.zero);
        expect(perBook.topProgressPosition, 'left');
        expect(source.topProgressPosition, 'left');
        // per-reader path: ReaderSettings._set uses value.toString() ('left'),
        // not the source PrefCodec ('s:left').
        expect(
          await db.getPref('src:reader_fushi:top_progress_position'),
          'left',
        );
      },
    );

    test('two books do not cross-contaminate', () async {
      final dbA = FushiDatabase.forTesting(NativeDatabase.memory());
      final dbB = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(dbA.close);
      addTearDown(dbB.close);

      final ReaderSettings bookA = ReaderSettings(dbA);
      final ReaderSettings bookB = ReaderSettings(dbB);
      await bookA.refreshFromDb();
      await bookB.refreshFromDb();

      await bookA.setTopProgressPosition('right');
      expect(bookA.topProgressPosition, 'right');
      expect(
        bookB.topProgressPosition,
        'center',
        reason: 'per-reader pref must not leak across books',
      );
    });
  });

  // 反馈 9BZA2runry 拍板：读数胶囊的「本次字数」「字/时」做成开关、默认关。
  group('session chars / chars-per-hour readouts default off (9BZA2runry)', () {
    setUp(() {
      ReaderFushiSource.readerSettings = null;
    });
    tearDown(() {
      ReaderFushiSource.readerSettings = null;
    });

    test('global source pref defaults to false and toggles on', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      MediaSource.setDatabase(db);

      final ReaderFushiSource source = ReaderFushiSource.instance;
      await MediaSource.reloadSharedPreferences();

      expect(source.showSessionChars, isFalse);
      expect(source.showCharsPerHour, isFalse);
      // 计时器段不在本次拍板范围内，维持默认显示。
      expect(source.showReadingTimer, isTrue);

      source.toggleShowSessionChars();
      source.toggleShowCharsPerHour();
      await Future<void>.delayed(Duration.zero);
      expect(source.showSessionChars, isTrue);
      expect(source.showCharsPerHour, isTrue);
      expect(await db.getPref('src:reader_fushi:show_session_chars'), 'b:true');
      expect(
        await db.getPref('src:reader_fushi:show_chars_per_hour'),
        'b:true',
      );
    });

    test('per-reader ReaderSettings defaults to false', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      MediaSource.setDatabase(db);

      final ReaderFushiSource source = ReaderFushiSource.instance;
      await MediaSource.reloadSharedPreferences();

      final ReaderSettings perBook = ReaderSettings(db);
      await perBook.refreshFromDb();
      ReaderFushiSource.readerSettings = perBook;

      expect(perBook.showSessionChars, isFalse);
      expect(perBook.showCharsPerHour, isFalse);
      expect(source.showSessionChars, isFalse);
      expect(source.showCharsPerHour, isFalse);

      source.toggleShowCharsPerHour();
      await Future<void>.delayed(Duration.zero);
      expect(perBook.showCharsPerHour, isTrue);
      expect(await db.getPref('src:reader_fushi:show_chars_per_hour'), 'true');
    });
  });
}
