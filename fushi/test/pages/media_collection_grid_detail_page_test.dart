import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_member_view.dart'
    show CollectionMemberInfo;
import 'package:fushi/src/media/collections/collection_one_key_sort.dart'
    show collectionDetailSortPrefKey, kCollectionDetailManualSortValue;
import 'package:fushi/src/pages/implementations/media_collection_grid_detail_page.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart'
    show MediaPosterDetailChrome;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout;
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlockScope;
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart'
    show SliverFushiCoverBlocks;
import 'package:fushi/src/utils/components/library_reorder.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shortcut_scope.dart';

/// 书籍合集详情页（[MediaCollectionGridDetailPage]）网格拖排 + 长按/右键上下文菜单
/// 真穿库验证：
///  - 长按整卡拖到新坑位 → `getCollectionItems` 的 sortIndex 真写穿（与库页合集行同源）；
///  - 长按原地松手弹上下文菜单（移出 + 打开）→ 移出真调 `removeFromCollection`；
///  - 菜单「打开」真回调 onOpenMember。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  Future<FushiDatabase> openDb() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  /// [localBooks]：成员书在本机（`epub_books` 行，成员键 = bookKey）。不在本机的
  /// 成员 = 只在其它设备上，删除确认会改走另一套文案（BUG-5889）。
  Future<({FushiDatabase db, MediaCollectionRow col})> seed({
    bool localBooks = false,
  }) async {
    final FushiDatabase db = await openDb();
    if (localBooks) {
      for (final String k in <String>['k1', 'k2', 'k3']) {
        await db
            .into(db.epubBooks)
            .insert(
              EpubBooksCompanion.insert(
                bookKey: k,
                title: k,
                epubPath: '/tmp/$k.epub',
                extractDir: StoredPath.external('/tmp/$k'),
                chapterCount: 1,
                chaptersJson: '[]',
                importedAt: 1000,
              ),
            );
      }
    }
    final int cid = await db.createMediaCollection('C');
    await db.addToCollection(cid, MediaKind.epub, 'k1');
    await db.addToCollection(cid, MediaKind.epub, 'k2');
    await db.addToCollection(cid, MediaKind.epub, 'k3');
    // 默认排序是卷号；拖排只在手动序下开放——模拟「用户保存过手动顺序」。
    await db.setPref(
      collectionDetailSortPrefKey(cid),
      kCollectionDetailManualSortValue,
    );
    final MediaCollectionRow col = (await db.getMediaCollectionById(cid))!;
    return (db: db, col: col);
  }

  /// 成员卡：纯视觉带 Key 的方块（真实调用方的卡片被详情页包进 IgnorePointer，
  /// 这里给个可定位的 Key 即可）。签名带可选 [onRemoveFromCollection] 注入点（详情页
  /// 会传 `() => _removeMember(row)`，供真实调用方把「移出合集」接进长按对话框）。
  Widget? cardBuilder(
    String mediaType,
    String entryKey, {
    VoidCallback? onRemoveFromCollection,
  }) => Container(
    key: ValueKey<String>('member-$entryKey'),
    color: Colors.blue,
    alignment: Alignment.center,
    child: Text(entryKey),
  );

  Widget wrapPage(
    MediaCollectionRow col,
    FushiDatabase db, {
    void Function(String mediaType, String entryKey)? onOpenMember,
  }) => TranslationProvider(
    child: withShortcutScope(
      MaterialApp(
        theme: gridShellTheme(),
        home: MediaCollectionGridDetailPage(
          database: db,
          collection: col,
          memberCardBuilder: cardBuilder,
          onOpenMember: onOpenMember,
          onChanged: () {},
        ),
      ),
    ),
  );

  /// M3E 详情页（8853cd4fc75）顶部是叠层封面 hero + 工具行，默认 800x600 测试
  /// 视口里成员网格整片落在可视区外（卡片中心 y≈728 > 600），触摸手势命中不到。
  /// 给一个桌面级视口，让成员网格与确认弹窗都在可视区内。
  void useDesktopView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('手机宽：封面排三列，搜索与动作同一行，切换键换视图', (WidgetTester tester) async {
    // 360～430 的常见机宽都要是三列（列宽由三等分反推，曾被浮点误差少算一列）。
    for (final double width in <double>[360, 375, 390, 393, 412, 430]) {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
      await tester.pumpWidget(
        KeyedSubtree(
          key: ValueKey<double>(width),
          child: wrapPage(s.col, s.db),
        ),
      );
      await tester.pumpAndSettle();
      final Set<double> tops = <double>{
        for (final String k in <String>['k1', 'k2', 'k3'])
          tester
              .getTopLeft(
                find.byKey(ValueKey<String>('member-$k'), skipOffstage: false),
              )
              .dy,
      };
      expect(tops, hasLength(1), reason: '$width 宽没排成三列');
      final Finder toggle = find.byKey(
        const ValueKey<String>('collection_detail_view_list'),
      );
      expect(
        tester.getCenter(toggle).dy,
        closeTo(
          tester
              .getCenter(
                find.byKey(const ValueKey<String>('collection_detail_search')),
              )
              .dy,
          2,
        ),
      );
      expect(tester.takeException(), isNull);
    }
    await tester.tap(
      find.byKey(const ValueKey<String>('collection_detail_view_list')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('collection_detail_view_grid')),
      findsOneWidget,
    );
  });

  testWidgets('长按整卡拖到新坑位 → sortIndex 真写穿 getCollectionItems', (
    WidgetTester tester,
  ) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    await tester.pumpWidget(wrapPage(s.col, s.db));
    await tester.pumpAndSettle();

    final List<MediaCollectionItemRow> before = await s.db.getCollectionItems(
      s.col.id,
    );
    expect(
      before.map((MediaCollectionItemRow r) => r.entryKey).toList(),
      <String>['k1', 'k2', 'k3'],
    );

    // 把 k1 长按拖到 k3 的坑位（同一行横向相邻）。
    final Offset start = tester.getCenter(
      find.byKey(const ValueKey<String>('member-k1')),
    );
    final Offset target = tester.getCenter(
      find.byKey(const ValueKey<String>('member-k3')),
    );
    // 触屏长按现在直接弹菜单（与库页同一时机），拖排走鼠标按住即拖；触屏拖排
    // 经菜单「排序」进入排序模式，见下方排序模式用例。
    final TestGesture gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset.lerp(start, target, 0.6)!);
    await tester.pump();
    await gesture.moveTo(target);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final List<MediaCollectionItemRow> after = await s.db.getCollectionItems(
      s.col.id,
    );
    expect(
      after.map((MediaCollectionItemRow r) => r.entryKey).toList(),
      <String>['k2', 'k3', 'k1'],
      reason: 'k1 拖到末位后成员序真变（getCollectionItems 按 sortIndex 升序）',
    );
    expect(after.map((MediaCollectionItemRow r) => r.sortIndex).toList(), <int>[
      0,
      1,
      2,
    ], reason: 'reorderCollectionItems 应把全表 sortIndex 回写成致密 0..n-1');
  });

  testWidgets('长按原地松手弹菜单（移出 + 打开）；移出真调 removeFromCollection', (
    WidgetTester tester,
  ) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    await tester.pumpWidget(wrapPage(s.col, s.db, onOpenMember: (_, __) {}));
    await tester.pumpAndSettle();

    final Offset center = tester.getCenter(
      find.byKey(const ValueKey<String>('member-k2')),
    );
    final TestGesture gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.up(); // 原地松手（未移动）→ 上下文菜单
    await tester.pumpAndSettle();

    // 菜单含移出 + 打开两项。
    expect(find.text(t.collection_remove_member), findsOneWidget);
    expect(find.text(t.collection_open), findsOneWidget);

    await tester.tap(find.text(t.collection_remove_member));
    await tester.pumpAndSettle();

    final List<MediaCollectionItemRow> after = await s.db.getCollectionItems(
      s.col.id,
    );
    expect(
      after.map((MediaCollectionItemRow r) => r.entryKey).toList(),
      <String>['k1', 'k3'],
      reason: '菜单「移出合集」应真把 k2 从合集移除（removeFromCollection）',
    );
  });

  testWidgets('hero 随 memberInfoRefresh 重算：读了另一本回来，整体进度跟着变'
      '（4h4uGUck4k）', (WidgetTester tester) async {
    // hero 的「继续」按钮已砍（2026-10-28）；重算链路仍由整体进度钉住。
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    final Map<String, double> progress = <String, double>{'k1': 0.3};
    final Set<String> done = <String>{};
    final ChangeNotifier refresh = ChangeNotifier();
    addTearDown(refresh.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: gridShellTheme(),
            home: MediaCollectionGridDetailPage(
              database: s.db,
              collection: s.col,
              memberCardBuilder: cardBuilder,
              onOpenMember: (String mediaType, String entryKey) {},
              onChanged: () {},
              memberInfoOf: (String mediaType, String entryKey) =>
                  CollectionMemberInfo(
                    title: 'T-$entryKey',
                    progress: progress[entryKey],
                    finished: done.contains(entryKey),
                  ),
              memberInfoRefresh: refresh,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 重设计外壳的合集 hero（海报 hero，2026-11-16 起；2026-11-12 起）不再画
    // 百分比大字，整体进度收成统计行「已读完 x/y」；重算链路由它钉住。
    final Finder finishedNone = find.textContaining(
      t.collection_detail_finished_count(done: 0, total: 3),
    );
    expect(finishedNone, findsOneWidget);

    // 在阅读器里读完了 k2（详情页压在阅读器之下，没有任何重建）；回来后调用方通知。
    done.add('k2');
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    refresh.notifyListeners();
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        t.collection_detail_finished_count(done: 1, total: 3),
      ),
      findsOneWidget,
      reason: '整体进度应随 memberInfoRefresh 重算',
    );
  });

  testWidgets('菜单「打开」真回调 onOpenMember', (WidgetTester tester) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    final List<String> opened = <String>[];
    await tester.pumpWidget(
      wrapPage(
        s.col,
        s.db,
        onOpenMember: (String mediaType, String entryKey) =>
            opened.add('$mediaType|$entryKey'),
      ),
    );
    await tester.pumpAndSettle();

    final Offset center = tester.getCenter(
      find.byKey(const ValueKey<String>('member-k2')),
    );
    final TestGesture gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.tap(find.text(t.collection_open));
    await tester.pumpAndSettle();

    expect(opened, <String>[
      'epub|k2',
    ], reason: '菜单「打开」应回调 onOpenMember(mediaType, entryKey)');
  });

  testWidgets('筛选态拖拽保序合并：隐藏成员留在原下标（不被挤到表尾）', (WidgetTester tester) async {
    useDesktopView(tester);
    final FushiDatabase db = await openDb();
    final int cid = await db.createMediaCollection('C');
    for (final String k in <String>['k1', 'k2', 'k3', 'k4', 'k5']) {
      await db.addToCollection(cid, MediaKind.epub, k);
    }
    // 默认排序是卷号（89481bfd8b2）；拖排只在手动序下开放。
    await db.setPref(
      collectionDetailSortPrefKey(cid),
      kCollectionDetailManualSortValue,
    );
    final MediaCollectionRow col = (await db.getMediaCollectionById(cid))!;

    // 模拟书架标签筛选：k2/k4 被过滤（builder 返回 null → 详情页跳过，不可见）。
    Widget? filteredBuilder(
      String mediaType,
      String entryKey, {
      VoidCallback? onRemoveFromCollection,
    }) {
      if (entryKey == 'k2' || entryKey == 'k4') return null;
      return Container(
        key: ValueKey<String>('member-$entryKey'),
        color: Colors.blue,
        alignment: Alignment.center,
        child: Text(entryKey),
      );
    }

    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: gridShellTheme(),
            home: MediaCollectionGridDetailPage(
              database: db,
              collection: col,
              memberCardBuilder: filteredBuilder,
              onChanged: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 可见成员：k1, k3, k5。把 k1 拖到 k5 的坑位（可见序 0 → 2）。
    final Offset start = tester.getCenter(
      find.byKey(const ValueKey<String>('member-k1')),
    );
    final Offset target = tester.getCenter(
      find.byKey(const ValueKey<String>('member-k5')),
    );
    final TestGesture gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset.lerp(start, target, 0.6)!);
    await tester.pump();
    await gesture.moveTo(target);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final List<MediaCollectionItemRow> after = await db.getCollectionItems(
      col.id,
    );
    final List<String> keys = after
        .map((MediaCollectionItemRow r) => r.entryKey)
        .toList();
    // 可见 [k1,k3,k5] → 拖成 [k3,k5,k1]；保序合并回全表，隐藏 k2/k4 原地不动。
    expect(keys, <String>[
      'k3',
      'k2',
      'k5',
      'k4',
      'k1',
    ], reason: '保序合并：可见槽按新可见序回填，隐藏成员留在原下标');
    expect(keys.indexOf('k2'), 1, reason: '隐藏成员 k2 下标不变（不被挤到表尾）');
    expect(keys.indexOf('k4'), 3, reason: '隐藏成员 k4 下标不变（不被挤到表尾）');
  });

  testWidgets('详情页给成员卡 builder 注入可用的「移出合集」回调（键盘/手柄移出入口）', (
    WidgetTester tester,
  ) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    final Map<String, VoidCallback> injected = <String, VoidCallback>{};
    Widget? capturingBuilder(
      String mediaType,
      String entryKey, {
      VoidCallback? onRemoveFromCollection,
    }) {
      expect(
        onRemoveFromCollection,
        isNotNull,
        reason: '详情页必须给每个成员卡注入「移出合集」回调',
      );
      injected['$mediaType|$entryKey'] = onRemoveFromCollection!;
      return Container(
        key: ValueKey<String>('member-$entryKey'),
        color: Colors.blue,
      );
    }

    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: gridShellTheme(),
            home: MediaCollectionGridDetailPage(
              database: s.db,
              collection: s.col,
              memberCardBuilder: capturingBuilder,
              onChanged: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(injected.containsKey('epub|k2'), isTrue);
    // 调用注入的回调 = 键盘/手柄用户在长按对话框点「移出合集」的等效路径。
    injected['epub|k2']!();
    await tester.pumpAndSettle();

    final List<MediaCollectionItemRow> after = await s.db.getCollectionItems(
      s.col.id,
    );
    expect(
      after.map((MediaCollectionItemRow r) => r.entryKey).toList(),
      <String>['k1', 'k3'],
      reason: '注入的移出回调应真把 k2 从合集移除（removeFromCollection）',
    );
  });

  // ── 「删除合集」连同成员本体一起删（复选框，默认不删=只解链老行为）───────────
  Widget wrapPageWithDelete(
    MediaCollectionRow col,
    FushiDatabase db, {
    Future<void> Function(
      List<MediaCollectionItemRow> members,
      bool deleteLocalFiles,
      bool deleteStatistics,
    )?
    onDeleteMembersMedia,
  }) => TranslationProvider(
    child: withShortcutScope(
      MaterialApp(
        theme: gridShellTheme(),
        home: MediaCollectionGridDetailPage(
          database: db,
          collection: col,
          memberCardBuilder: cardBuilder,
          onChanged: () {},
          onDeleteMembersMedia: onDeleteMembersMedia,
        ),
      ),
    ),
  );

  testWidgets('删除合集：未注入删本体回调 → 弹窗无复选框，仅解散容器（老行为零变化）', (
    WidgetTester tester,
  ) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    await tester.pumpWidget(wrapPage(s.col, s.db)); // 不传 onDeleteMembersMedia
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(t.delete_collection));
    await tester.pumpAndSettle();
    expect(
      find.text(t.delete_collection_also_books),
      findsNothing,
      reason: '无删本体回调时不应出现「同时删除其中的书」复选框',
    );

    await tester.tap(find.text(t.delete_collection).last); // 确认删除
    await tester.pumpAndSettle();
    expect(
      await s.db.getMediaCollectionById(s.col.id),
      isNull,
      reason: '删合集仍只解散容器（deleteMediaCollection）',
    );
  });

  testWidgets('删除合集：复选框默认不勾 → 回调不触发，只解散容器', (WidgetTester tester) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed(
      localBooks: true,
    );
    final List<MediaCollectionItemRow> passed = <MediaCollectionItemRow>[];
    await tester.pumpWidget(
      wrapPageWithDelete(
        s.col,
        s.db,
        onDeleteMembersMedia:
            (
              List<MediaCollectionItemRow> members,
              bool deleteLocalFiles,
              bool deleteStatistics,
            ) async => passed.addAll(members),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(t.delete_collection));
    await tester.pumpAndSettle();
    expect(
      find.text(t.delete_collection_also_books),
      findsOneWidget,
      reason: '注入删本体回调后应出现复选框',
    );

    await tester.tap(find.text(t.delete_collection).last); // 不勾直接删
    await tester.pumpAndSettle();
    expect(passed, isEmpty, reason: '未勾选复选框不应删成员本体');
    expect(await s.db.getMediaCollectionById(s.col.id), isNull);
  });

  // BUG-5889：与库页合集菜单同一判据 / 文案（collection_remote_only.dart）。
  testWidgets('删除合集：成员全不在本机 → 写明会同步删除其它设备上的合集，无连带删勾选', (
    WidgetTester tester,
  ) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    final List<MediaCollectionItemRow> passed = <MediaCollectionItemRow>[];
    await tester.pumpWidget(
      wrapPageWithDelete(
        s.col,
        s.db,
        onDeleteMembersMedia:
            (
              List<MediaCollectionItemRow> members,
              bool deleteLocalFiles,
              bool deleteStatistics,
            ) async => passed.addAll(members),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(t.delete_collection));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(t.delete_collection_remote_only_warning),
      findsOneWidget,
    );
    expect(find.text(t.delete_collection_also_books), findsNothing);

    await tester.tap(find.text(t.delete_collection).last);
    await tester.pumpAndSettle();
    expect(passed, isEmpty);
    expect(await s.db.getMediaCollectionById(s.col.id), isNull);
  });

  testWidgets('删除合集：勾选「同时删除其中的书」→ 回调收到全部成员再解散容器', (WidgetTester tester) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed(
      localBooks: true,
    );
    final List<String> passed = <String>[];
    await tester.pumpWidget(
      wrapPageWithDelete(
        s.col,
        s.db,
        onDeleteMembersMedia:
            (
              List<MediaCollectionItemRow> members,
              bool deleteLocalFiles,
              bool deleteStatistics,
            ) async => passed.addAll(
              members.map(
                (MediaCollectionItemRow r) => '${r.mediaType}|${r.entryKey}',
              ),
            ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(t.delete_collection));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.delete_collection_also_books)); // 勾选
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.delete_collection).last); // 确认删除
    await tester.pumpAndSettle();

    expect(passed, <String>[
      'epub|k1',
      'epub|k2',
      'epub|k3',
    ], reason: '勾选后应把全部成员按 (mediaType,entryKey) 传给删本体回调');
    expect(
      await s.db.getMediaCollectionById(s.col.id),
      isNull,
      reason: '删成员本体后仍解散容器',
    );
  });

  group('长按与库页一致 + 触屏排序模式', () {
    testWidgets('触屏长按到时即弹成员菜单（不等松手），菜单里有「排序」', (WidgetTester tester) async {
      useDesktopView(tester);
      final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
      await tester.pumpWidget(wrapPage(s.col, s.db, onOpenMember: (_, __) {}));
      await tester.pumpAndSettle();

      final TestGesture press = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey<String>('member-k2'))),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 400));
      // 手指还按着：菜单已经出来。
      expect(find.text(t.collection_remove_member), findsOneWidget);
      expect(find.text(t.library_reorder_action), findsOneWidget);
      await press.up();
      await tester.pumpAndSettle();
      expect(find.text(t.collection_remove_member), findsOneWidget);
    });

    testWidgets('菜单「排序」进入排序模式：触屏按住即拖、落盘，「完成」退出', (WidgetTester tester) async {
      useDesktopView(tester);
      final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
      await tester.pumpWidget(wrapPage(s.col, s.db, onOpenMember: (_, __) {}));
      await tester.pumpAndSettle();

      await tester.longPress(find.byKey(const ValueKey<String>('member-k1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.library_reorder_action));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('library_reorder_bar')),
        findsOneWidget,
      );

      final Offset start = tester.getCenter(
        find.byKey(const ValueKey<String>('member-k1')),
      );
      final Offset target = tester.getCenter(
        find.byKey(const ValueKey<String>('member-k3')),
      );
      final TestGesture gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 150));
      await gesture.moveTo(Offset.lerp(start, target, 0.6)!);
      await tester.pump();
      await gesture.moveTo(target);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(
        (await s.db.getCollectionItems(
          s.col.id,
        )).map((MediaCollectionItemRow r) => r.entryKey).toList(),
        <String>['k2', 'k3', 'k1'],
      );
      expect(
        find.text(t.collection_remove_member),
        findsNothing,
        reason: '排序模式下长按不弹菜单',
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('library_reorder_done')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('library_reorder_bar')),
        findsNothing,
      );
    });

    testWidgets('成员菜单交给调用方构建时，「排序」入口指向本页', (WidgetTester tester) async {
      useDesktopView(tester);
      final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
      VoidCallback? entry;
      await tester.pumpWidget(
        TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              theme: gridShellTheme(),
              home: MediaCollectionGridDetailPage(
                database: s.db,
                collection: s.col,
                memberCardBuilder: cardBuilder,
                onShowMemberMenu:
                    (
                      String mediaType,
                      String entryKey, {
                      required VoidCallback onRemoveFromCollection,
                    }) async {
                      // 调用方（库页）用自己的 context 弹菜单：同步派发期间读到的
                      // 必须是合集页的入口。
                      entry = libraryReorderEntryOf(
                        tester.element(find.byType(MaterialApp)),
                      );
                    },
                onChanged: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.byKey(const ValueKey<String>('member-k2')));
      await tester.pumpAndSettle();
      expect(entry, isNotNull);
      entry!();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('library_reorder_bar')),
        findsOneWidget,
      );
    });
  });

  group('iPad 合集反馈（2026-10-18）', () {
    /// 四卷合集、默认排序（卷号，非手动序 → 走非拖排网格）。
    Future<({FushiDatabase db, MediaCollectionRow col})> seedSeries() async {
      final FushiDatabase db = await openDb();
      final int cid = await db.createMediaCollection('S');
      for (final String k in <String>['k1', 'k2', 'k3', 'k4']) {
        await db.addToCollection(cid, MediaKind.epub, k);
      }
      return (db: db, col: (await db.getMediaCollectionById(cid))!);
    }

    /// 1、2 卷读完（2 最后读），3、4 卷没有进度信息（未下载 / 远端占位 → resolver
    /// 返回 null）——用户截图的数据形状。
    CollectionMemberInfo? seriesInfo(String mediaType, String entryKey) =>
        switch (entryKey) {
          'k1' => const CollectionMemberInfo(
            title: 'T-k1',
            finished: true,
            lastReadAt: 100,
          ),
          'k2' => const CollectionMemberInfo(
            title: 'T-k2',
            finished: true,
            lastReadAt: 200,
          ),
          _ => null,
        };

    Widget seriesPage(
      ({FushiDatabase db, MediaCollectionRow col}) s, {
      List<String>? opened,
      List<String>? menus,
    }) => TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: gridShellTheme(),
          home: MediaCollectionGridDetailPage(
            database: s.db,
            collection: s.col,
            memberCardBuilder: cardBuilder,
            onOpenMember: (String mediaType, String entryKey) =>
                opened?.add(entryKey),
            onShowMemberMenu:
                (
                  String mediaType,
                  String entryKey, {
                  required VoidCallback onRemoveFromCollection,
                }) async => menus?.add(entryKey),
            onChanged: () {},
            memberInfoOf: seriesInfo,
          ),
        ),
      ),
    );

    testWidgets('整体进度分母是全部成员：2 / 4 读完（不是 2 / 2）', (WidgetTester tester) async {
      useDesktopView(tester);
      await tester.pumpWidget(seriesPage(await seedSeries()));
      await tester.pumpAndSettle();

      // 合集信息块的统计行：分母是全部 4 个成员（不是有进度信息的 2 个）。
      expect(
        find.textContaining(
          t.collection_detail_finished_count(done: 2, total: 4),
        ),
        findsOneWidget,
      );
    });

    // 重设计外壳的合集 hero（海报 hero；用户 2026-11-12 三轮
    // 「重新设计」后的版式）只有封面 / 合集名 / 统计 / 标签，没有「继续」主
    // 按钮——续读走点成员卡。是否要把「继续」加回信息块待所有者拍板（PR #3397）。
    testWidgets('合集信息块没有「继续」按钮；点成员卡打开那一本', (WidgetTester tester) async {
      useDesktopView(tester);
      final List<String> opened = <String>[];
      await tester.pumpWidget(seriesPage(await seedSeries(), opened: opened));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('collection_detail_poster_hero')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('collection_detail_continue')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey<String>('member-k2')));
      await tester.pumpAndSettle();
      expect(opened, <String>['k2']);
    });

    testWidgets('非拖排网格触屏长按弹库页同一份卡片菜单，不进多选', (WidgetTester tester) async {
      useDesktopView(tester);
      final List<String> opened = <String>[];
      final List<String> menus = <String>[];
      await tester.pumpWidget(
        seriesPage(await seedSeries(), opened: opened, menus: menus),
      );
      await tester.pumpAndSettle();

      final TestGesture gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey<String>('member-k3'))),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(menus, <String>['k3'], reason: '长按应弹调用方的卡片菜单');

      // 没进多选：再轻点另一张卡是「打开」，不是切换勾选。
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey<String>('member-k4'))),
      );
      await tester.pumpAndSettle();
      expect(opened, <String>['k4']);
    });

    testWidgets('默认卷号排序下也能拖：拖完按显示序落盘并切到手动序', (WidgetTester tester) async {
      // 用户实报「合集不能拖动排序」：默认排序是卷号，此前只有手动序才进拖排网格。
      useDesktopView(tester);
      final ({FushiDatabase db, MediaCollectionRow col}) s = await seedSeries();
      await tester.pumpWidget(seriesPage(s));
      await tester.pumpAndSettle();

      final Offset start = tester.getCenter(
        find.byKey(const ValueKey<String>('member-k1')),
      );
      final Offset target = tester.getCenter(
        find.byKey(const ValueKey<String>('member-k3')),
      );
      final TestGesture gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(Offset.lerp(start, target, 0.6)!);
      await tester.pump();
      await gesture.moveTo(target);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(
        (await s.db.getCollectionItems(
          s.col.id,
        )).map((MediaCollectionItemRow r) => r.entryKey).toList(),
        // 卷号序下显示为 k3、k4、T-k1、T-k2（k3 / k4 无标题信息，按键名排在
        // 「T-」前）；k1 拖到 k3 的格子 → 按拖完的**显示序**落盘。
        <String>['k1', 'k3', 'k4', 'k2'],
      );
      expect(
        await s.db.getPref(collectionDetailSortPrefKey(s.col.id)),
        kCollectionDetailManualSortValue,
        reason: '拖过一次即记为手动序，下次进来仍是拖完的顺序',
      );
    });

    testWidgets('成员右键把指针锚点交给库页菜单，长按不给（右键菜单 / 长按抽屉分流）', (
      WidgetTester tester,
    ) async {
      useDesktopView(tester);
      final List<Offset?> anchors = <Offset?>[];
      final ({FushiDatabase db, MediaCollectionRow col}) s = await seedSeries();
      await tester.pumpWidget(
        TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              theme: gridShellTheme(),
              home: MediaCollectionGridDetailPage(
                database: s.db,
                collection: s.col,
                memberCardBuilder: cardBuilder,
                onOpenMember: (_, __) {},
                onShowMemberMenu:
                    (
                      String mediaType,
                      String entryKey, {
                      required VoidCallback onRemoveFromCollection,
                    }) async => anchors.add(activeContextMenuAnchor),
                onChanged: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Offset k2 = tester.getCenter(
        find.byKey(const ValueKey<String>('member-k2')),
      );
      final TestGesture mouse = await tester.startGesture(
        k2,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();

      final TestGesture touch = await tester.startGesture(k2);
      await tester.pump(const Duration(milliseconds: 600));
      await touch.up();
      await tester.pumpAndSettle();

      expect(anchors, hasLength(2));
      expect(anchors[0], isNotNull, reason: '右键要弹在指针处');
      expect(anchors[1], isNull, reason: '长按走抽屉 / 对话框');
    });

    testWidgets('顶栏不再有与 hero「编辑标签」重复的标签按钮', (WidgetTester tester) async {
      useDesktopView(tester);
      await tester.pumpWidget(seriesPage(await seedSeries()));
      await tester.pumpAndSettle();

      // 「编辑标签」只有一个：头部带文字的按钮，顶栏没有。
      expect(find.text(t.collection_detail_edit_tags), findsOneWidget);
      expect(find.byTooltip(t.collection_detail_edit_tags), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>('collection_detail_poster_hero'),
          ),
          matching: find.byKey(
            const ValueKey<String>('collection_detail_edit_tags'),
          ),
        ),
        findsOneWidget,
      );
    });
  });

  testWidgets('调用方判读完（finished=true，进度未满）在 hero 统计与列表态同判为已读完', (
    WidgetTester tester,
  ) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    CollectionMemberInfo? infoOf(String mediaType, String entryKey) =>
        switch (entryKey) {
          'k1' => const CollectionMemberInfo(title: 'T-k1', finished: true),
          'k2' => const CollectionMemberInfo(
            title: 'T-k2',
            progress: 0.99,
            finished: true,
          ),
          'k3' => const CollectionMemberInfo(title: 'T-k3', progress: 0.4),
          _ => null,
        };

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: gridShellTheme(),
          home: MediaCollectionGridDetailPage(
            database: s.db,
            collection: s.col,
            memberCardBuilder: cardBuilder,
            onOpenMember: (_, __) {},
            onChanged: () {},
            memberInfoOf: infoOf,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        t.collection_detail_finished_count(done: 2, total: 3),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('collection_detail_view_list')),
    );
    await tester.pumpAndSettle();

    expect(find.text(t.shelf_filter_read_status_finished), findsNWidgets(2));
    expect(
      find.text('${t.shelf_filter_read_status_reading} · 40%'),
      findsOneWidget,
    );
  });

  testWidgets('重设计外壳：裸图标页头 + 合集头部，拼贴布局下成员排库墙同款色块', (WidgetTester tester) async {
    useDesktopView(tester);
    final ({FushiDatabase db, MediaCollectionRow col}) s = await seed();
    final List<String> opened = <String>[];
    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            // 默认库页布局 2026-11-15 起是封面网格：本例守拼贴，显式钉住。
            theme: shellLayoutTheme(ShellContentLayout.collage),
            home: MediaCollectionGridDetailPage(
              database: s.db,
              collection: s.col,
              memberCardBuilder: cardBuilder,
              onOpenMember: (String mediaType, String entryKey) =>
                  opened.add(entryKey),
              onChanged: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 页头：不挂 AppBar，合集管理动作是裸图标（tooltip 不变）。
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(MediaPosterDetailChrome), findsOneWidget);
    expect(find.byTooltip(t.rename_collection), findsOneWidget);
    expect(find.byTooltip(t.delete_collection), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('collection_detail_poster_hero')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('collection_detail_edit_tags')),
      findsOneWidget,
    );
    // 拼贴布局：成员格在色块布局里，卡片收到色块尺寸档。
    expect(find.byType(SliverFushiCoverBlocks), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey<String>('member-k1')),
        matching: find.byType(FushiCoverBlockScope),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey<String>('member-k2')));
    await tester.pumpAndSettle();
    expect(opened, <String>['k2']);
  });
}
