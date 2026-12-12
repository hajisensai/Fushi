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
import '../helpers/series_scrape_seed.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

/// 去碎片方案 A（spec 2026-07-12 分区拍板）+ 封面卡形态（用户拍板 2026-07-22）
/// + TODO-2486 混排墙形态（用户拍板设计稿 2026-08-01）：
/// 构造「最近」模式下散卡 A > 合集 > 散卡 B 的排序局面，锁死两条不变量：
///  ① 合集封面卡在墙里排在所有散卡之前（合集区在前），即使某散卡比它「更最近」；
///  ② 合集卡与散卡合成**单一**混排墙（Wrap 流式换行；旧横排行形态是「行
///     slivers + 网格」两段式；更旧的交错布局把散卡切成多个残段网格）。
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync('fushi_partition_pp');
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
    storeDir = Directory.systemTemp.createTempSync('fushi_partition');
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);

    // 合集（2 集，成员 recent = importedAt 1/4）。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/ep1'),
        title: const Value('第1集'),
        videoPath: Value(rootRegistry.toStored('/abs/ep1.mp4')),
        importedAt: Value(DateTime(2026, 1, 4).millisecondsSinceEpoch),
      ),
    );
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/ep2'),
        title: const Value('第2集'),
        videoPath: Value(rootRegistry.toStored('/abs/ep2.mp4')),
        importedAt: Value(DateTime(2026, 1, 2).millisecondsSinceEpoch),
      ),
    );
    final int collectionId = await createSeriesCollection(
      db,
      '某番剧',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'video/ep1');
    await db.addToCollection(collectionId, MediaKind.video, 'video/ep2');

    // 散卡 A：最近观看 = now（「最近」序里排最前，旧布局会压在合集行之上）。
    // 不设 lastPositionMs——带进度行的卡标题 y 会比无进度卡低，干扰同行断言。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/looseA'),
        title: const Value('Loose New'),
        videoPath: Value(rootRegistry.toStored('/abs/loose_a.mp4')),
        importedAt: Value(DateTime(2026, 1, 5).millisecondsSinceEpoch),
      ),
    );
    // v92：观看只写 `study_segments`，「最近观看」时刻取该 uid 段的 max(endAt)。
    final DateTime watchedAt = DateTime.now();
    await db.upsertStudySegment(
      StudySegmentsCompanion.insert(
        uid: FushiDatabase.newStudySegmentUid(),
        deviceId: await db.getOrCreateStudyDeviceId(),
        mediaKind: kActivityMediaVideo,
        mediaKey: 'video/looseA',
        title: 'Loose New',
        startAt: watchedAt.millisecondsSinceEpoch - 1000,
        endAt: watchedAt.millisecondsSinceEpoch,
        dateKey: _kCal.dateKeyOf(watchedAt),
        hour: watchedAt.hour,
        durationMs: const Value(1000),
        chars: const Value(1),
        updatedAt: watchedAt.millisecondsSinceEpoch,
      ),
    );
    // 散卡 B：importedAt 1/3（「最近」序里排在合集 1/4 之后——旧交错布局下
    // A 与 B 被合集行切成两个残段）。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/looseB'),
        title: const Value('Loose Old'),
        videoPath: Value(rootRegistry.toStored('/abs/loose_b.mp4')),
        importedAt: Value(DateTime(2026, 1, 3).millisecondsSinceEpoch),
      ),
    );
    // 「系列」墙只收有 AniDB 主身份的条目。本文件测的是「合集封面卡排在所有散卡
    // 之前、二者合成单一混排墙」——散卡不种身份就根本不进墙，混排顺序无从断言。
    await seedAniDbLooseIdentity(db, 'video/looseA', title: 'Loose New');
    await seedAniDbLooseIdentity(db, 'video/looseB', title: 'Loose Old');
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
        // #792 分区化后「合集卡+散卡单一混排墙」（_buildLocalVideoSlivers）
        // 只在 series 分区渲染，钉住该分区。
        home: Scaffold(
          body: HomeVideoPage(
            repo: VideoBookRepository(db),
            section: VideoLibrarySection.series,
          ),
        ),
      ),
    ),
  );

  testWidgets('合集封面卡排在所有散卡之前；合集卡+散卡合成单一混排墙', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // 网格 cell 序 = 阅读序（先行后列）：合集卡必须在两张散卡之前——即使散卡
    // 「更最近」（方案 A 合集区在前拍板；封面卡形态下体现为网格前排 cell）。
    final Offset collectionPos = tester.getTopLeft(find.text('某番剧').last);
    final Offset looseAPos = tester.getTopLeft(find.text('Loose New').last);
    final Offset looseBPos = tester.getTopLeft(find.text('Loose Old').last);
    bool cellBefore(Offset a, Offset b) =>
        a.dy < b.dy || (a.dy == b.dy && a.dx < b.dx);
    expect(
      cellBefore(collectionPos, looseAPos),
      isTrue,
      reason: '合集卡必须排在散卡之前——即使散卡「更最近」',
    );
    expect(cellBefore(collectionPos, looseBPos), isTrue);
    // 单一混排墙 = 主滚动区里恰好一个 SliverGrid（合集卡与散卡同墙；旧横排行形态是
    // 「行 slivers + 网格」两段式，更旧的交错布局把散卡切成两个网格段）。
    // 墙必须是视口裁剪的 sliver：TODO-2486 的 `SliverToBoxAdapter + Wrap` 每帧把
    // 全部 cell 一起 build + layout，Jellyfin/Emby 大库进「系列」页直接卡死；
    // Wrap / SliverToBoxAdapter 回潮即红。
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(SliverGrid),
      ),
      findsOneWidget,
      reason: '合集卡与散卡必须合成单一混排墙（SliverGrid）',
    );
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Wrap),
      ),
      findsNothing,
      reason: '墙不得回退成非懒构建的 Wrap（每帧全量 build，大库卡死）',
    );
    // 封面卡形态：合集卡在，成员卡不再出现在库页（成员收进详情页）。
    expect(
      find.byKey(const ValueKey<String>('home_video_video/ep1')),
      findsNothing,
      reason: '合集成员卡不再直接渲染在库页（封面卡形态）',
    );
  });
}
