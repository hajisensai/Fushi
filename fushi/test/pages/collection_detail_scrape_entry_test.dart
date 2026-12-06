import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi/src/pages/implementations/media_collection_detail_page.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

/// legacy cover scraper 已退出生产 UI：合集详情的管理菜单和集卡菜单都不得再
/// 暴露旧在线匹配/重刮入口（旧 TMDB 标题匹配 `showCollectionScrapeDialog`）。
///
/// 但「不得走 legacy」 ≠ 「合集不能重刮」：`1637876c64` 把 legacy 入口删掉时
/// **连带删光了合集语境下的一切重刮入口**，用户手上一个刮错的合集在库页和详情页
/// 都成了断头路（来源页的作用域是扫描根，替代不了「重刮这一个合集」）。所以本
/// 守卫是双向的：既钉死 legacy 不复活，也钉死 canonical 入口必须在场——只有否定
/// 断言的守卫，被人把功能整个删光时照样是绿的（BUG-2374）。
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

  Future<List<VideoBookRow>> loadMembers() async {
    final List<MediaCollectionItemRow> items = await db.getCollectionItems(
      collectionId,
    );
    final List<VideoBookRow> all = await db.allVideoBooks();
    final Map<String, VideoBookRow> byUid = <String, VideoBookRow>{
      for (final VideoBookRow row in all) row.bookUid: row,
    };
    return <VideoBookRow>[
      for (final MediaCollectionItemRow item in items)
        if (byUid[item.entryKey] case final VideoBookRow row) row,
    ];
  }

  Widget buildApp({
    Future<void> Function(MediaCollectionRow collection)? onRescrapeCollection,
    Future<File?> Function(String workTitle)? onPickOnlineCover,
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
            for (final VideoBookRow row in await loadMembers())
              CollectionEpisodeSlot.local(row),
          ],
          onOpenEpisode: (VideoBookRow _) {},
          onChanged: () {},
          onRescrapeCollection: onRescrapeCollection,
          onPickOnlineCover: onPickOnlineCover,
        ),
      ),
    ),
  );

  void useSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> openEpisodeMenu(WidgetTester tester, String uid) async {
    final Finder card = find.byKey(
      ValueKey<String>('collection-episode-row-$uid'),
    );
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(card),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('没有刮削 controller 时不渲染任何重刮入口', (WidgetTester tester) async {
    useSurface(tester);
    // 不注入 onRescrapeCollection = 拿不到刮削 controller 的装配，此时菜单里
    // 一条重刮入口都不该有。
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    // 宽屏：管理动作默认平铺成页头图标钮（label 在 tooltip），不再藏在「⋯」里。

    expect(
      find.byTooltip(t.collection_rescrape),
      findsNothing,
      reason: '没有 controller 就渲染重刮入口 = 点了必然什么都不发生',
    );
    expect(find.byTooltip(t.collection_sort_by_season), findsOneWidget);
  });

  testWidgets('注入 controller 后管理菜单必须有 canonical 重刮入口', (
    WidgetTester tester,
  ) async {
    useSurface(tester);
    final List<int> rescraped = <int>[];
    await tester.pumpWidget(
      memoryHostScope(
        _testHost,
        buildApp(
          onRescrapeCollection: (MediaCollectionRow collection) async =>
              rescraped.add(collection.id),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 宽屏：管理动作默认平铺成页头图标钮（label 在 tooltip），不再藏在「⋯」里。

    expect(
      find.byTooltip(t.collection_rescrape),
      findsOneWidget,
      reason: '「重刮这一个合集」是 BUG-1662 的诉求，来源页的扫描根作用域替代不了',
    );

    await tester.tap(find.byTooltip(t.collection_rescrape));
    await tester.pumpAndSettle();
    expect(rescraped, <int>[
      collectionId,
    ], reason: '菜单项必须真的把当前合集交给注入的重刮实现，不能只是长得像');
  });

  testWidgets('管理菜单提供合集封面设置，且未设封面时不显示恢复默认', (WidgetTester tester) async {
    useSurface(tester);
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    // 宽屏：管理动作默认平铺成页头图标钮（label 在 tooltip），不再藏在「⋯」里。

    expect(
      find.byTooltip(t.collection_cover_set),
      findsOneWidget,
      reason: '合集封面此前没有任何用户入口，只有刮削和下载导入会写',
    );
    expect(
      find.byTooltip(t.collection_cover_reset),
      findsNothing,
      reason: 'coverPath 为空时没有可恢复的东西，不该占一行菜单',
    );
  });

  // BUG-2999：设置封面曾经只剩本地文件——2026-08-23 换 canonical 资料源时旧
  // 「在线匹配海报」整条删掉，没有接到新资料源上。在线入口由库页注入（候选搜索
  // 要刮削 controller），注入了就必须在菜单里、且真的调用注入的实现。
  testWidgets('BUG-2999 未注入在线选图时不渲染在线搜索封面', (WidgetTester tester) async {
    useSurface(tester);
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    // 宽屏：管理动作默认平铺成页头图标钮（label 在 tooltip），不再藏在「⋯」里。

    expect(find.byTooltip(t.collection_cover_set), findsOneWidget);
    expect(
      find.byTooltip(t.video_cover_online_search),
      findsNothing,
      reason: '拿不到刮削 controller 时画在线入口 = 点了必然什么都不发生',
    );
  });

  testWidgets('BUG-2999 注入在线选图后管理菜单提供在线搜索封面并按合集名搜索', (
    WidgetTester tester,
  ) async {
    useSurface(tester);
    final List<String> searched = <String>[];
    await tester.pumpWidget(
      memoryHostScope(
        _testHost,
        buildApp(
          onPickOnlineCover: (String workTitle) async {
            searched.add(workTitle);
            return null; // 用户在搜索框里取消
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 宽屏：管理动作默认平铺成页头图标钮（label 在 tooltip），不再藏在「⋯」里。

    expect(
      find.byTooltip(t.collection_cover_set),
      findsOneWidget,
      reason: '本地选图入口照旧在场',
    );
    expect(
      find.byTooltip(t.video_cover_online_search),
      findsOneWidget,
      reason: '设置封面不能只剩本地文件',
    );

    await tester.tap(find.byTooltip(t.video_cover_online_search));
    await tester.pumpAndSettle();
    expect(searched, <String>['Show'], reason: '菜单项必须真的调用注入的在线选图，并以合集名作初始搜索词');
    expect(
      (await db.getMediaCollectionById(collectionId))?.coverPath,
      isNull,
      reason: '取消时不得写任何封面',
    );
  });

  testWidgets('管理动作默认展开：宽屏平铺不画「⋯」，窄屏放不下才收进「⋯」', (WidgetTester tester) async {
    const Key moreKey = ValueKey<String>('collection-detail-manage-more');
    useSurface(tester);
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();
    expect(find.byKey(moreKey), findsNothing, reason: '宽屏放得下，不该收起');
    expect(find.byTooltip(t.collection_cover_set), findsOneWidget);
    expect(find.byTooltip(t.rename_collection), findsOneWidget);

    tester.view.physicalSize = const Size(420, 1600);
    await tester.pumpAndSettle();
    expect(find.byKey(moreKey), findsOneWidget, reason: '窄屏放不下，收进「⋯」');
    expect(find.byTooltip(t.rename_collection), findsNothing);
    await tester.tap(find.byKey(moreKey));
    await tester.pumpAndSettle();
    expect(find.text(t.rename_collection), findsOneWidget);
    expect(find.text(t.collection_cover_set), findsOneWidget);
  });

  testWidgets('集卡菜单不暴露 legacy 条目信息重刮入口', (WidgetTester tester) async {
    useSurface(tester);
    await tester.pumpWidget(memoryHostScope(_testHost, buildApp()));
    await tester.pumpAndSettle();

    await openEpisodeMenu(tester, 'video/e2');

    expect(
      find.text(t.video_scrape_info),
      findsNothing,
      reason: '单集不得再打开带 legacy 重刮/在线匹配动作的旧资料弹窗',
    );
    // 统一条目菜单（#4b）「整理」段至多 4 行：本地集的「移出合集」排在「打开文件
    // 位置 / 选择集数 / 移到分栏… / 排序」之后，按骨架约定溢出进「更多 ›」。
    await tester.tap(find.byKey(const ValueKey<String>('item_menu_more')));
    await tester.pumpAndSettle();
    expect(
      find.text(t.video_scrape_info),
      findsNothing,
      reason: '「更多 ›」二级菜单里同样不得有旧资料弹窗入口',
    );
    expect(
      find.text(t.collection_remove_member),
      findsOneWidget,
      reason: '非刮削菜单项不受影响',
    );
  });
}
