import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/video_progress_seed.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

/// 排序交互重设计层次 A（spec 2026-07-12）：视频库「排序方式」菜单端到端接线。
///
/// 锁死三件事：①默认「最近观看」= watch-stats 最新者在前、无记录退导入时间
/// （用户拍板的默认值变化）；②菜单切「名称」走 natural 序（第9话 < 第10话）、
/// 切「导入时间」新导入在前；③选择写穿偏好 `video_sort_mode`（跨启动记住）。
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync('fushi_sort_mode_pp');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pathProviderDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (pathProviderDir.existsSync()) {
      pathProviderDir.deleteSync(recursive: true);
    }
  });

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late PlatformServices platformServices;
  late FakeAnkiRepository ankiRepository;
  late AppModel appModel;
  late Directory storeDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_sort_mode');
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) {
      storeDir.deleteSync(recursive: true);
    }
  });

  Widget buildApp() => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        theme: gridShellTheme(),
        // #792 分区化后全量墙卡只在 allVideos 分区渲染,钉住该分区。
        home: Scaffold(
          body: HomeVideoPage(
            repo: VideoBookRepository(db),
            section: VideoLibrarySection.allVideos,
          ),
        ),
      ),
    ),
  );

  /// 三张散卡从左到右的标题序（同一行内按 x 坐标）。
  List<String> cardOrder(WidgetTester tester, List<String> titles) {
    final List<({String title, double x})> found = <({String title, double x})>[
      for (final String title in titles)
        (title: title, x: tester.getTopLeft(find.text(title).last).dx),
    ];
    found.sort((a, b) => a.x.compareTo(b.x));
    return <String>[for (final r in found) r.title];
  }

  Future<void> seedThreeVideos() async {
    // Beta：导入居中（1/2），有观看痕迹（watch-stats lastModified = now，最新）。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/beta'),
        title: const Value('Beta'),
        videoPath: Value(rootRegistry.toStored('/abs/beta.mp4')),
        importedAt: Value(DateTime(2026, 1, 2).millisecondsSinceEpoch),
      ),
    );
    await seedVideoProgress(db, 'video/beta', positionMs: 60000);
    // Alpha 第10话：导入最新（1/3），无观看记录。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/a10'),
        title: const Value('Alpha 第10话'),
        videoPath: Value(rootRegistry.toStored('/abs/a10.mp4')),
        importedAt: Value(DateTime(2026, 1, 3).millisecondsSinceEpoch),
      ),
    );
    // Alpha 第9话：导入最旧（1/1），无观看记录。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/a9'),
        title: const Value('Alpha 第9话'),
        videoPath: Value(rootRegistry.toStored('/abs/a9.mp4')),
        importedAt: Value(DateTime(2026, 1, 1).millisecondsSinceEpoch),
      ),
    );
    // v92：观看只写 `study_segments`，「最近观看」时刻取该 uid 段的 max(endAt)。
    final DateTime watchedAt = DateTime.now();
    await db.upsertStudySegment(
      StudySegmentsCompanion.insert(
        uid: FushiDatabase.newStudySegmentUid(),
        deviceId: await db.getOrCreateStudyDeviceId(),
        mediaKind: kActivityMediaVideo,
        mediaKey: 'video/beta',
        title: 'Beta',
        startAt: watchedAt.millisecondsSinceEpoch - 1000,
        endAt: watchedAt.millisecondsSinceEpoch,
        dateKey: _kCal.dateKeyOf(watchedAt),
        hour: watchedAt.hour,
        durationMs: const Value(1000),
        chars: const Value(1),
        updatedAt: watchedAt.millisecondsSinceEpoch,
      ),
    );
  }

  const List<String> allTitles = <String>['Beta', 'Alpha 第10话', 'Alpha 第9话'];

  testWidgets('默认最近观看：看过的在前，没看过的按导入时间倒序；切名称/导入时间真重排 + 写穿偏好', (
    WidgetTester tester,
  ) async {
    // v68 起散装也进 hero（本用例三张全是散卡，Beta 在看 → 顶部多出一块全宽
    // hero），视口抬高让墙卡仍在首屏内被懒构建出来——本用例断言的是墙卡排序，
    // 不是 hero。
    tester.view.physicalSize = const Size(1280, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await seedThreeVideos();
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // 默认 recent：Beta（watch-stats=now 最新）→ Alpha 第10话（导入 1/3）→
    // Alpha 第9话（导入 1/1）。
    expect(cardOrder(tester, allTitles), <String>[
      'Beta',
      'Alpha 第10话',
      'Alpha 第9话',
    ], reason: '默认「最近观看」：有观看痕迹者最前，其余退导入时间倒序');

    // 切「名称」：natural 序 → 第9话 < 第10话 < Beta。
    // 设计稿 #video V2：排序并进「筛选与排序」面板（排序方式在最前）。
    await tester.tap(
      find.byKey(const ValueKey<String>('video-library-filter-button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.sort_title).last);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(cardOrder(tester, allTitles), <String>[
      'Alpha 第9话',
      'Alpha 第10话',
      'Beta',
    ], reason: '名称模式必须 natural 排序（第9话 < 第10话，不是字典序）');
    expect(prefs.videoSortModeName, 'title', reason: '选择必须写穿偏好');

    // 切「导入时间」：新导入在前。
    // 设计稿 #video V2：排序并进「筛选与排序」面板（排序方式在最前）。
    await tester.tap(
      find.byKey(const ValueKey<String>('video-library-filter-button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.sort_imported).last);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(cardOrder(tester, allTitles), <String>[
      'Alpha 第10话',
      'Beta',
      'Alpha 第9话',
    ], reason: '导入时间模式：新导入在前');
    expect(prefs.videoSortModeName, 'imported');
  });

  testWidgets('偏好持久化：带 video_sort_mode=title 开页直接按名称序渲染', (
    WidgetTester tester,
  ) async {
    // v68 起散装也进 hero（本用例三张全是散卡，Beta 在看 → 顶部多出一块全宽
    // hero），视口抬高让墙卡仍在首屏内被懒构建出来——本用例断言的是墙卡排序，
    // 不是 hero。
    tester.view.physicalSize = const Size(1280, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await seedThreeVideos();
    await prefs.setVideoSortModeName('title');
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    expect(cardOrder(tester, allTitles), <String>[
      'Alpha 第9话',
      'Alpha 第10话',
      'Beta',
    ], reason: '开页读偏好：上次选的名称序直接生效');
  });

  testWidgets('页面开着时切配置：排序方式与手动序当场换成新配置的', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await seedThreeVideos();
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    expect(cardOrder(tester, allTitles), allTitles, reason: '前提：最近观看');

    await switchProfilePrefs(prefs, db, <String, Object>{
      'video_sort_mode': 'title',
    });
    await tester.pumpAndSettle();
    expect(cardOrder(tester, allTitles), <String>[
      'Alpha 第9话',
      'Alpha 第10话',
      'Beta',
    ]);

    await switchProfilePrefs(prefs, db, <String, Object>{
      'video_sort_mode': 'manual',
      'library_manual_order::video': 'video/a10\nvideo/a9\nvideo/beta',
    });
    await tester.pumpAndSettle();
    expect(cardOrder(tester, allTitles), <String>[
      'Alpha 第10话',
      'Alpha 第9话',
      'Beta',
    ]);
  });
}
