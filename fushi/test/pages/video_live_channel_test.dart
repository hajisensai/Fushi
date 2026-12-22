// 播放页的直播频道域（live_channel.part.dart）：列表是全部频道、上一台 / 下一台在分组里
// 首尾相接、断流不当播完（不弹下一集）、加载 / 失败页能直接换台、点播条目不受影响。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/pump_real_until.dart';

class _TestAppModel extends AppModel {
  _TestAppModel(PlatformServices platformServices, this._db)
    : super(platformServices) {
    themeNotifier = _TestAppModelTheme();
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

/// [_TestAppModel] 覆写的 [ThemeNotifier] 成员。
class _TestAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late Directory storeDir;
  late PlatformServices platformServices;
  late FakeAnkiRepository ankiRepository;
  late AppModel appModel;

  setUpAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => Directory.systemTemp.path,
    );
  });

  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
  });

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_live_channel');
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = _TestAppModel(platformServices, db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  });

  Widget wrap(Widget page) => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
    ],
    child: TranslationProvider(child: MaterialApp(home: page)),
  );

  /// 交替推真实异步与假时钟（与 video_page_load_failures_test 同一手法），直到 [done]。
  Future<void> driveUntil(WidgetTester tester, bool Function() done) async {
    await pumpRealUntil(
      tester,
      done,
      what: 'done()',
      realStep: const Duration(milliseconds: 50),
      pumpStep: const Duration(milliseconds: 20),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }

  Future<void> channel(String id, {String ext = 'm3u8'}) => db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: 'video/iptv/s-$id',
      title: 'Ch $id',
      // 保留端口 1：立刻拒连，测试不出网。
      videoPath: rootRegistry.toStored('http://127.0.0.1:1/$id.$ext'),
    ),
  );

  Future<int> group(String name, List<String> ids) async {
    final int id = await db.createMediaCollection(
      name,
      collectionType: 'playlist',
    );
    for (final String c in ids) {
      await db.addToCollection(id, MediaKind.video, 'video/iptv/s-$c');
    }
    return id;
  }

  VideoFushiPage page(WidgetTester tester) =>
      tester.widget<VideoFushiPage>(find.byType(VideoFushiPage).last);

  final Finder next = find.byKey(
    const ValueKey<String>('video-live-channel-next'),
  );
  final Finder previous = find.byKey(
    const ValueKey<String>('video-live-channel-previous'),
  );

  testWidgets('不用等死台：直接换到下一台，在分组里首尾相接，带上那个分组', (WidgetTester tester) async {
    late int sports;
    await tester.runAsync(() async {
      for (final String id in <String>['a', 'b', 'c', 'd']) {
        await channel(id);
      }
      await group('News', <String>['a', 'b']);
      sports = await group('Sports', <String>['c', 'd']);
    });
    await tester.pumpWidget(
      wrap(
        VideoFushiPage(
          bookUid: 'video/iptv/s-d',
          repo: VideoBookRepository(db),
          playlistCollectionId: sports,
        ),
      ),
    );
    await driveUntil(tester, () => next.evaluate().isNotEmpty);
    expect(previous, findsOneWidget);

    await tester.tap(next);
    await driveUntil(tester, () => page(tester).bookUid == 'video/iptv/s-c');
    expect(page(tester).playlistCollectionId, sports);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('直播 EOF 是断流：不弹「下一集」倒计时，也不自动换台', (WidgetTester tester) async {
    late int news;
    await tester.runAsync(() async {
      await channel('a');
      await channel('b');
      news = await group('News', <String>['a', 'b']);
    });
    await tester.pumpWidget(
      wrap(
        VideoFushiPage(
          bookUid: 'video/iptv/s-a',
          repo: VideoBookRepository(db),
          playlistCollectionId: news,
        ),
      ),
    );
    await driveUntil(tester, () => next.evaluate().isNotEmpty);
    final VideoFushiTestHooks hooks =
        tester.state(find.byType(VideoFushiPage)) as VideoFushiTestHooks;

    // 滑动窗口直播会报出「时长」，EOF 恰好落在窗口末尾：点播口径会判成播完。
    for (int i = 0; i < 3 && !hooks.debugLoadFailed; i++) {
      hooks.debugHandlePlaybackEnded(positionMs: 59000, durationMs: 60000);
      await tester.pump(const Duration(milliseconds: 50));
      expect(hooks.debugAutoAdvanceCountdownSeconds, isNull);
    }
    // 重连后没播出来又断：停在失败态，换台按钮还在。
    await driveUntil(tester, () => hooks.debugLoadFailed);
    expect(hooks.debugAutoAdvanceCountdownSeconds, isNull);
    expect(page(tester).bookUid, 'video/iptv/s-a');
    expect(next, findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('频道列表里的点播文件不进频道模式', (WidgetTester tester) async {
    late int films;
    await tester.runAsync(() async {
      await channel('f1', ext: 'mp4');
      await channel('f2', ext: 'mp4');
      films = await group('Films', <String>['f1', 'f2']);
    });
    await tester.pumpWidget(
      wrap(
        VideoFushiPage(
          bookUid: 'video/iptv/s-f1',
          repo: VideoBookRepository(db),
          playlistCollectionId: films,
        ),
      ),
    );
    final VideoFushiTestHooks hooks =
        tester.state(find.byType(VideoFushiPage)) as VideoFushiTestHooks;
    // 推到取流已发起（合集列表在它之前建好）。
    await driveUntil(
      tester,
      () => hooks.debugLoadFailed || hooks.debugHasPendingController,
    );
    expect(next, findsNothing);
    expect(previous, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
