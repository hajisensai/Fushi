import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/collections_page.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/test_platform_services.dart';

class _SelectRecorder extends QueryInterceptor {
  final List<String> selects = <String>[];

  /// 非空时，下一条读制卡历史的语句等它完成后抛错（只一条）。
  Completer<void>? failNextMinedRead;

  int countOf(String table) =>
      selects.where((String s) => s.contains(table)).length;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    selects.add(statement);
    final Completer<void>? fail = failNextMinedRead;
    if (fail != null && statement.contains('"mined_sentences"')) {
      failNextMinedRead = null;
      await fail.future;
      throw const FileSystemException('injected read failure');
    }
    return super.runSelect(executor, statement, args);
  }
}

/// 收藏夹页只读瘦投影、有声书的 cue 点播放才取之后，「库里变了列表跟着变」由表级写入信号
/// 保证：开着页时别处写入（同步落库、阅读器里制卡、取消收藏）、重新进页（备份合并后重启）、
/// 上锁口径变化，列表都要对得上库。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('fushi_collections_refresh');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => tempDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  late FushiDatabase db;
  late _SelectRecorder recorder;
  late AppModel appModel;
  late ValueNotifier<MediaVisibility> visibility;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    recorder = _SelectRecorder();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(recorder),
    );
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs);
    visibility = ValueNotifier<MediaVisibility>(MediaVisibility.all);
  });

  tearDown(() async {
    FushiToast.debugReset();
    visibility.dispose();
    await db.close();
  });

  Future<void> mine(
    String sentence, {
    String source = kFavoriteSentenceSourceBook,
    String? bookKey,
  }) => db.addMinedSentence(
    source: source,
    dateKey: '2026-06-21',
    expression: sentence,
    glossary: '<style>x</style>',
    sentence: sentence,
    documentTitle: 'Some Book',
    bookKey: bookKey,
  );

  Future<void> pumpPage(WidgetTester tester) async {
    FushiToast.navigatorKey = appModel.navigatorKey;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: TranslationProvider(
          child: withShortcutScope(
            ValueListenableBuilder<MediaVisibility>(
              valueListenable: visibility,
              builder: (_, MediaVisibility value, Widget? child) =>
                  mediaVisibilityScopeForTest(visibility: value, child: child!),
              child: MaterialApp(
                navigatorKey: appModel.navigatorKey,
                home: const CollectionsPage(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> open(WidgetTester tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
  }

  /// 有声书的在盘检查是真 IO，假时钟里推不动。
  Future<void> settleWithIo(WidgetTester tester, Finder until) => pumpRealUntil(
    tester,
    () => until.evaluate().isNotEmpty,
    what: '$until',
    pumpStep: const Duration(milliseconds: 50),
  );

  testWidgets('打开列表不读释义，视频行一条语句取齐', (WidgetTester tester) async {
    await mine('本の文。');
    for (int i = 0; i < 3; i++) {
      await mine(
        '動画の文$i。',
        source: kFavoriteSentenceSourceVideo,
        bookKey: 'video/$i',
      );
    }
    recorder.selects.clear();
    await open(tester);

    expect(find.text('本の文。'), findsOneWidget);
    expect(recorder.countOf('"mined_sentences"'), 1);
    expect(
      recorder.selects.where(
        (String s) =>
            s.contains('mined_sentences') &&
            (s.contains('glossary') || s.contains('*')),
      ),
      isEmpty,
    );
    expect(recorder.countOf('video_book'), 1);
  });

  testWidgets('开着页时别处写入 / 删除，列表就地跟上', (WidgetTester tester) async {
    await mine('最初の文。');
    await open(tester);

    await mine('あとから来た文。');
    await tester.pump();
    expect(find.text('最初の文。'), findsOneWidget, reason: '就地刷新期间不退回转圈，滚动位置不丢');
    await tester.pumpAndSettle();
    expect(find.text('あとから来た文。'), findsOneWidget);

    // 同步落库收藏句的那条写口。
    final FavoriteSentenceRepository favorites = FavoriteSentenceRepository(db);
    await favorites.replaceAll(<FavoriteSentence>[
      FavoriteSentence(
        id: 'remote',
        text: '同期された文。',
        bookTitle: '本',
        createdAt: DateTime(2026, 7),
        source: kFavoriteSentenceSourceBook,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('同期された文。'), findsOneWidget);

    await favorites.removeById('remote');
    await db.removeMinedSentence(
      (await db.getMinedSentenceMetas())
          .firstWhere((MinedSentenceMeta m) => m.sentence == '最初の文。')
          .id,
    );
    await tester.pumpAndSettle();
    expect(find.text('同期された文。'), findsNothing);
    expect(find.text('最初の文。'), findsNothing);
    expect(find.text('あとから来た文。'), findsOneWidget);
  });

  testWidgets('被别的页面盖住时不读库，回来只补读一次', (WidgetTester tester) async {
    await mine('最初の文。');
    await open(tester);
    appModel.navigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: SizedBox())),
    );
    await tester.pumpAndSettle();

    recorder.selects.clear();
    for (int i = 0; i < 5; i++) {
      await mine('読書中の文$i。');
      await tester.pumpAndSettle();
    }
    int listReads() => recorder.selects
        .where(
          (String s) =>
              s.contains('mined_sentences') && s.contains('document_title'),
        )
        .length;
    expect(listReads(), 0);

    appModel.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(listReads(), 1);
    expect(find.text('読書中の文4。'), findsOneWidget);
  });

  testWidgets('合并导入的旧历史：重新进页就在，按制卡时刻排在后面', (WidgetTester tester) async {
    await mine('新しい文。');
    // 与备份合并引擎同一形状：裸语句、不带 id、不发表级通知（合并后 app 重启）。
    await db.customStatement(
      'INSERT INTO mined_sentences (source, date_key, sentence, created_at) '
      "VALUES ('book', '2020-01-01', '昔の文。', 1577836800000)",
    );
    await open(tester);
    expect(
      tester.getTopLeft(find.text('新しい文。')).dy,
      lessThan(tester.getTopLeft(find.text('昔の文。')).dy),
    );
  });

  testWidgets('上锁口径变化：上锁的作品立刻不列，解锁后回来', (WidgetTester tester) async {
    await mine('秘密の文。', bookKey: 'secret');
    await mine('普通の文。');
    await db.setMediaLocked(TagHostKind.epub, 'secret', true);
    final MediaVisibility locked = MediaVisibility.fromSnapshot(
      await MediaLockSnapshot.load(db),
    );
    await open(tester);
    expect(find.text('秘密の文。'), findsOneWidget);

    visibility.value = locked;
    await tester.pumpAndSettle();
    expect(find.text('秘密の文。'), findsNothing);
    expect(find.text('普通の文。'), findsOneWidget);

    visibility.value = MediaVisibility.all;
    await tester.pumpAndSettle();
    expect(find.text('秘密の文。'), findsOneWidget);
  });

  /// 转圈时 pumpAndSettle 永远等不到头，按次数推帧。
  Future<void> pumpFrames(WidgetTester tester) async {
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  int loggedFailures() => ErrorLogService.instance.entries
      .where((ErrorLogEntry e) => e.error.contains('injected read failure'))
      .length;

  testWidgets('第一次读取失败、期间又有写入：接着重读，列表是新值，不停在转圈', (WidgetTester tester) async {
    await mine('最初の文。');
    final Completer<void> fail = recorder.failNextMinedRead = Completer<void>();
    final int logged = loggedFailures();
    await pumpPage(tester);
    await pumpFrames(tester);
    expect(recorder.failNextMinedRead, isNull, reason: '首读应已停在那条语句上');
    expect(find.text(t.collection_loading_hint), findsOneWidget);

    await mine('読み込み中に来た文。');
    await pumpFrames(tester);
    fail.complete();
    await pumpFrames(tester);
    expect(find.text(t.collection_loading_hint), findsNothing);
    expect(find.text('最初の文。'), findsOneWidget);
    expect(find.text('読み込み中に来た文。'), findsOneWidget);
    expect(loggedFailures(), logged + 1, reason: '失败的那次要留下记录');
  });

  testWidgets('第一次读取失败、期间上锁口径变了：按新口径重读，不停在转圈', (WidgetTester tester) async {
    await mine('秘密の文。', bookKey: 'secret');
    await mine('普通の文。');
    await db.setMediaLocked(TagHostKind.epub, 'secret', true);
    final MediaVisibility locked = MediaVisibility.fromSnapshot(
      await MediaLockSnapshot.load(db),
    );
    final Completer<void> fail = recorder.failNextMinedRead = Completer<void>();
    await pumpPage(tester);
    await pumpFrames(tester);
    expect(recorder.failNextMinedRead, isNull);

    visibility.value = locked;
    await pumpFrames(tester);
    fail.complete();
    await pumpFrames(tester);
    expect(find.text(t.collection_loading_hint), findsNothing);
    expect(find.text('普通の文。'), findsOneWidget);
    expect(find.text('秘密の文。'), findsNothing);
  });

  testWidgets('读取失败又没有新请求：抛出错误、显示可重试的错误占位，旧口径的行不亮出来', (
    WidgetTester tester,
  ) async {
    await mine('秘密の文。', bookKey: 'secret');
    await mine('普通の文。');
    await db.setMediaLocked(TagHostKind.epub, 'secret', true);
    final MediaVisibility locked = MediaVisibility.fromSnapshot(
      await MediaLockSnapshot.load(db),
    );
    await open(tester);
    expect(find.text('秘密の文。'), findsOneWidget);

    final List<Object> thrown = <Object>[];
    recorder.failNextMinedRead = Completer<void>()..complete();
    // 页面不等 _load 的结果，抛出的错误落在触发它的那一帧所在的 zone。
    await runZonedGuarded(() async {
      visibility.value = locked;
      await pumpFrames(tester);
    }, (Object error, StackTrace _) => thrown.add(error));
    expect(thrown.single, isA<FileSystemException>());
    expect(find.text(t.collection_loading_hint), findsNothing);
    expect(find.text(t.error_load_failed), findsOneWidget);
    expect(find.text('秘密の文。'), findsNothing);

    await tester.tap(find.text(t.retry));
    await pumpFrames(tester);
    expect(find.text(t.error_load_failed), findsNothing);
    expect(find.text('普通の文。'), findsOneWidget);
    expect(find.text('秘密の文。'), findsNothing);
  });

  testWidgets('有声书的 cue 点播放那一刻才读，每次现取（开着页时换过字幕也不会拿旧的）', (
    WidgetTester tester,
  ) async {
    final File audio = File('${tempDir.path}/a.mp3')
      ..writeAsBytesSync(<int>[0]);
    final AudiobookRepository repo = AudiobookRepository(db);
    AudioCue cue(String text) => AudioCue()
      ..bookKey = 'ab'
      ..chapterHref = 'c'
      ..sentenceIndex = 0
      ..textFragmentId = ''
      ..text = text
      ..startMs = 0
      ..endMs = 1000
      ..audioFileIndex = 0;
    await tester.runAsync(() async {
      await db.ensureAudiobookRow('ab');
      await db.patchAudiobook(
        'ab',
        AudiobooksCompanion(
          audioPathsJson: Value<List<StoredPathElement>?>(<StoredPathElement>[
            StoredPath.external(audio.path),
          ]),
        ),
      );
      await repo.saveCues(bookKey: 'ab', cues: <AudioCue>[cue('別の台詞')]);
      await mine('照合できない文。', bookKey: 'ab');
    });
    int cueReads() => recorder.selects
        .where((String s) => s.contains('audio_cues') && s.contains('*'))
        .length;
    recorder.selects.clear();
    await pumpPage(tester);
    final Finder play = find.byIcon(FushiIcons.volumeUp);
    await settleWithIo(tester, play);
    expect(cueReads(), 0, reason: '列表不读 cue 内容');

    await tester.tap(play);
    await settleWithIo(tester, find.text(t.srt_audio_unresolved));
    expect(cueReads(), 1);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tester.tap(play);
    await settleWithIo(tester, find.text(t.srt_audio_unresolved));
    expect(cueReads(), 2);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}
