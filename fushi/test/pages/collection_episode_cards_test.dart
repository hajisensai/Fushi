import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi/src/pages/implementations/media_collection_detail_page.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_grid.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';

import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

/// TODO-2491 集列表：
/// ① 集级刮削集名/简介上卡（无刮削回落文件名标题）；
/// ② 重设计外壳（海报面板剧照格，[MediaPosterEpisodeTile]）：分集区正文宽
///    ≥ [kMediaPosterEpisodeGridMinWidth] 走剧照网格（≥ 2 列），更窄一集一行；
/// ③ 集卡右键菜单提供「移出合集」（管理能力收进菜单后不得丢失）。
void main() {
  setUp(() async => _testHost = await openMemoryHost());
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late int collectionId;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    for (final (String uid, String title) in const <(String, String)>[
      ('video/e1', 'Show 01'),
      ('video/e2', 'Show 02'),
    ]) {
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value(uid),
          title: Value(title),
          videoPath: Value(rootRegistry.toStored('/v/$title.mkv')),
        ),
      );
    }
    collectionId = await db.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'video/e1');
    await db.addToCollection(collectionId, MediaKind.video, 'video/e2');
  });

  tearDown(() => db.close());

  Future<void> seedEpisodeMeta() async {
    await db.upsertVideoScrapeMeta(
      VideoScrapeMetaCompanion.insert(
        bookUid: 'video/e1',
        source: 'bangumi',
        subjectId: '100',
        title: '出会い',
        summary: const Value<String?>('主角与伙伴初次相遇的一集。'),
        episodeNumber: const Value<int?>(1),
        scrapedAt: DateTime(2026),
      ),
    );
  }

  Future<List<VideoBookRow>> loadMembers() async {
    final List<MediaCollectionItemRow> items = await db.getCollectionItems(
      collectionId,
    );
    final List<VideoBookRow> all = await db.allVideoBooks();
    final Map<String, VideoBookRow> byUid = <String, VideoBookRow>{
      for (final VideoBookRow r in all) r.bookUid: r,
    };
    return <VideoBookRow>[
      for (final MediaCollectionItemRow it in items)
        if (byUid[it.entryKey] case final VideoBookRow row) row,
    ];
  }

  Widget buildApp({
    Future<void> Function(List<String> bookUids)? onOrganizeFilenames,
  }) => TranslationProvider(
    child: withShortcutScope(
      MaterialApp(
        home: MediaCollectionDetailPage(
          database: db,
          collection: MediaCollectionRow(
            origin: 'user',
            organizeAliases: '',
            id: collectionId,
            name: 'Show',
            collectionType: 'playlist',
            coverSource: null,
            sortOrder: 0,
            createdAt: 0,
            orderUpdatedAt: 0,
          ),
          loadEpisodes: () async => <CollectionEpisodeSlot>[
            for (final VideoBookRow row in await (loadMembers)())
              CollectionEpisodeSlot.local(row),
          ],
          onOpenEpisode: (VideoBookRow _) {},
          onChanged: () {},
          onOrganizeFilenames: onOrganizeFilenames,
        ),
      ),
    ),
  );

  void useSurface(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Finder cardOf(String uid) =>
      find.byKey(ValueKey<String>('collection-episode-row-$uid'));

  /// 统一条目菜单（#4b）「整理」段至多 [MediaItemDialogFrame.organizeMaxRows]
  /// 行（含「排序」簇）：本地集已有「打开文件位置 / 选择集数 / 移到分栏… /
  /// 排序」四行，「移出合集」按骨架约定溢出进「更多 ›」，进度组（标记已看 /
  /// 清除观看进度）本来就在「更多 ›」里。打开那个二级菜单。
  Future<void> openMoreSubmenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey<String>('item_menu_more')));
    await tester.pumpAndSettle();
  }

  testWidgets('集级刮削集名/简介上卡；未刮削的集回落文件名标题', (WidgetTester tester) async {
    useSurface(tester, const Size(1280, 1600));
    await seedEpisodeMeta();
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    expect(find.textContaining('出会い'), findsWidgets, reason: 'e1 有集级刮削 → 集名上卡');
    expect(
      find.descendant(
        of: cardOf('video/e1'),
        matching: find.textContaining('主角与伙伴初次相遇'),
      ),
      findsOneWidget,
      reason: '集简介上卡（重设计剧照格同样保留集级简介）',
    );
    expect(
      find.descendant(
        of: find.byType(FushiReorderableGrid),
        matching: find.textContaining('Show 02'),
      ),
      findsOneWidget,
      reason: 'e2 无集级刮削 → 回落文件名标题',
    );
  });

  /// BUG-1546：超长发布文件名在集卡里必须两行换行，不得单行省略。
  Future<void> expectLongTitleWraps(WidgetTester tester, Size surface) async {
    useSurface(tester, surface);
    const String longTitle =
        '[VCB-Studio] Gekijouban Hibike! Euphonium Todoketai Melody '
        '[IV][Ma10p_1080p][x265_flac] 特典映像';
    // 覆写第 1 集标题（首卡必在视口内；追加第 3 集会落在懒加载网格视口外）。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/e1'),
        title: const Value(longTitle),
        videoPath: Value(rootRegistry.toStored('/v/Show 01.mkv')),
      ),
    );
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    // 限定在集卡内找标题——页面 hero（接着看卡等）也会渲染同一条目标题。
    final RenderParagraph title = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: cardOf('video/e1'),
        matching: find.textContaining('Todoketai Melody'),
      ),
    );
    final TextStyle style = title.text.style!;
    final double lineHeight = (style.fontSize ?? 14) * (style.height ?? 1.5);
    expect(
      title.size.height,
      greaterThan(lineHeight * 1.5),
      reason:
          '这条发布名在集卡宽下必然超过一行；只有一行高说明集卡标题又被 '
          'maxLines:1 单行截断（BUG-1546 回归），集号/规格被省略号吃掉',
    );
    expect(
      tester.takeException(),
      isNull,
      reason: '两行标题 + 状态行必须仍在格高内，不得 RenderFlex 溢出',
    );
  }

  // 700 宽 = 剧照网格（竖排格）；500 宽 = 一集一行。两种版式都不得单行截断。
  for (final (String layout, Size surface) in const <(String, Size)>[
    ('剧照网格', Size(700, 1600)),
    ('一集一行', Size(500, 1600)),
  ]) {
    testWidgets('BUG-1546（$layout）：超长文件名标题两行换行显示，不再单行截断', (
      WidgetTester tester,
    ) async {
      await expectLongTitleWraps(tester, surface);
    });
  }

  testWidgets('宽屏两列：两张集卡同一行', (WidgetTester tester) async {
    useSurface(tester, const Size(1600, 1600));
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    final Offset c1 = tester.getTopLeft(cardOf('video/e1'));
    final Offset c2 = tester.getTopLeft(cardOf('video/e2'));
    expect(c1.dy, c2.dy, reason: '宽屏剧照网格：第 1、2 集应并排同一行');
    expect(c2.dx, greaterThan(c1.dx));
  });

  testWidgets('正文 ≥ 560 即走剧照网格：700 宽两集并排', (WidgetTester tester) async {
    useSurface(tester, const Size(700, 1600));
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    final Offset c1 = tester.getTopLeft(cardOf('video/e1'));
    final Offset c2 = tester.getTopLeft(cardOf('video/e2'));
    expect(c1.dy, c2.dy, reason: '剧照网格至少两列：第 1、2 集同一行');
    expect(c2.dx, greaterThan(c1.dx));
  });

  testWidgets('窄屏（正文 < 560）一集一行：集卡纵向堆叠', (WidgetTester tester) async {
    useSurface(tester, const Size(500, 1600));
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    final Offset c1 = tester.getTopLeft(cardOf('video/e1'));
    final Offset c2 = tester.getTopLeft(cardOf('video/e2'));
    expect(c1.dx, c2.dx, reason: '一集一行：集卡左缘对齐');
    expect(c2.dy, greaterThan(c1.dy));
  });

  testWidgets('历史 Bangumi 绑定不再暴露会触网的分集外链菜单项', (WidgetTester tester) async {
    useSurface(tester, const Size(1280, 1600));
    await db.upsertCollectionScrapeMeta(
      CollectionScrapeMetaCompanion.insert(
        collectionId: Value<int>(collectionId),
        source: 'bangumi',
        subjectId: '100',
        title: 'Show',
        scrapedAt: DateTime(2026),
      ),
    );
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(cardOf('video/e1')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      find.byIcon(Icons.open_in_new),
      findsNothing,
      reason: '历史绑定只读兼容，不得重新构造外部网络入口',
    );
    await openMoreSubmenu(tester);
    expect(
      find.byIcon(Icons.open_in_new),
      findsNothing,
      reason: '「更多 ›」二级菜单里同样不得有外链项',
    );
    expect(find.text(t.collection_remove_member), findsOneWidget);
  });

  testWidgets('未刮削合集：集卡菜单不出现 Bangumi 外链项', (WidgetTester tester) async {
    useSurface(tester, const Size(1280, 1600));
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(cardOf('video/e1')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.open_in_new), findsNothing);
    await openMoreSubmenu(tester);
    expect(find.byIcon(Icons.open_in_new), findsNothing);
    expect(
      find.text(t.collection_remove_member),
      findsOneWidget,
      reason: '菜单本身不依赖刮削绑定',
    );
    // 关掉菜单，别把打开的菜单留给下一个用例。
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
  });

  Future<void> openEpisodeMenu(WidgetTester tester, String uid) async {
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(cardOf(uid)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('单集菜单「整理文件名」：库页注入了才出现，点了交出这一集（ZDYNkAP3Ln）', (
    WidgetTester tester,
  ) async {
    useSurface(tester, const Size(1280, 1600));
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();
    await openEpisodeMenu(tester, 'video/e1');
    expect(find.text(t.video_filename_organize_action), findsNothing);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();

    final List<List<String>> calls = <List<String>>[];
    await tester.pumpWidget(
      memoryHostScope(
        _testHost,
        buildApp(
          onOrganizeFilenames: (List<String> uids) async => calls.add(uids),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openEpisodeMenu(tester, 'video/e2');
    await tester.tap(find.text(t.video_filename_organize_action));
    await tester.pumpAndSettle();
    expect(calls, <List<String>>[
      <String>['video/e2'],
    ]);
  });

  testWidgets('本机已有文件的集：菜单不出「下载本集」，改出「打开文件位置」', (WidgetTester tester) async {
    useSurface(tester, const Size(1280, 1600));
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    await openEpisodeMenu(tester, 'video/e1');
    expect(
      find.text(t.collection_episode_download),
      findsNothing,
      reason: '文件已在本地，下载本集没有意义（用户实报）',
    );
    expect(
      find.text(t.media_file_location_open),
      findsOneWidget,
      reason: '桌面端本地集必须能在文件管理器里定位到文件',
    );
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
  });

  testWidgets('集卡右键菜单「清除观看进度」只对有痕迹的集出现，点了真清行', (WidgetTester tester) async {
    useSurface(tester, const Size(1280, 1600));
    // e1 看完；e2 误点开看了两秒退出（用户实报形状）。
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey('video/e1'), positionMs: 1400000, at: 1000);
    await VideoProgressStore.of(db).markCompleted(
      'video/e1',
      at: (DateTime(2026, 1, 1)).millisecondsSinceEpoch,
    );
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey('video/e2'), positionMs: 2000, at: 2000);
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    await openEpisodeMenu(tester, 'video/e2');
    await openMoreSubmenu(tester);
    expect(
      find.text(t.video_watch_progress_clear),
      findsOneWidget,
      reason: '有观看痕迹的集必须给「清除观看进度」',
    );
    await tester.tap(find.text(t.video_watch_progress_clear));
    await tester.pumpAndSettle();
    // 先过确认框（学习记录两条勾选默认都不勾 = 统计不动）。
    await tester.tap(find.text(t.library_progress_reset_confirm));
    await tester.pumpAndSettle();

    final VideoBookRow e2 = (await db.getVideoBookByBookUid('video/e2'))!;
    expect(e2.lastPositionMs, 0);
    expect(e2.lastPlayedAt, isNull, reason: '菜单必须真写穿 DB，且时刻一起清');
    expect(
      (await db.getVideoBookByBookUid('video/e1'))!.completedAt,
      isNotNull,
      reason: '只清点名的那一集',
    );

    // 清完再右键同一集：没有痕迹了，按钮不再出现。
    await openEpisodeMenu(tester, 'video/e2');
    await openMoreSubmenu(tester);
    expect(find.text(t.video_watch_progress_clear), findsNothing);
    expect(
      find.text(t.collection_remove_member),
      findsOneWidget,
      reason: '菜单本身仍弹，缺的只是这一条',
    );
  });

  testWidgets('集卡右键菜单「移出合集」真移出（管理能力收进菜单不丢失）', (WidgetTester tester) async {
    useSurface(tester, const Size(1280, 1600));
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(cardOf('video/e2')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pumpAndSettle();

    await openMoreSubmenu(tester);
    expect(
      find.text(t.collection_remove_member),
      findsOneWidget,
      reason: '右键集卡必须弹出上下文菜单',
    );
    await tester.tap(find.text(t.collection_remove_member));
    await tester.pumpAndSettle();
    // 确认框（FushiDestructiveConfirmDialog）→ 确认移出。
    await tester.tap(find.text(t.collection_remove_member).last);
    await tester.pumpAndSettle();

    final List<MediaCollectionItemRow> items = await db.getCollectionItems(
      collectionId,
    );
    expect(
      items.map((MediaCollectionItemRow it) => it.entryKey).toList(),
      <String>['video/e1'],
      reason: '菜单移出必须真写穿 DB',
    );
  });
}
