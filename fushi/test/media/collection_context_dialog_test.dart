import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/collections/collection_context_dialog.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart'
    show DialogListAction, MediaItemDialogFrame;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

import '../helpers/item_menu.dart';

/// 三库页统一合集上下文菜单的**行为**守卫（破坏性分支优先）。
///
/// 该弹窗是书/视频/游戏三页共用的唯一合集菜单，含「删除合集」这条不可撤销动作，
/// 且删除有两条语义完全不同的路径：
///   1. 只删合集容器（解链）——成员媒体一条不动；
///   2. 勾选「连同成员一起删」——先由调用方注入的 `onDeleteMembersMedia` 删成员
///      本体，再解散容器。
/// 两条路径混淆 = 用户数据丢失，故必须有行为测试钉死，而不是只靠源码扫描。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Future<(FushiDatabase, MediaCollectionRow)> buildCollection({
    bool withMembers = true,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int id = await db.createMediaCollection('collection-a');
    if (withMembers) {
      for (final String key in <String>['book-1', 'book-2']) {
        await db
            .into(db.epubBooks)
            .insert(
              EpubBooksCompanion.insert(
                bookKey: key,
                title: key,
                epubPath: '/tmp/$key.epub',
                extractDir: StoredPath.external('/tmp/$key'),
                chapterCount: 1,
                chaptersJson: '[]',
                importedAt: 1000,
              ),
            );
      }
      await db.addToCollection(id, MediaKind.epub, 'book-1');
      await db.addToCollection(id, MediaKind.epub, 'book-2');
    }
    final MediaCollectionRow row = (await db.getAllMediaCollections())
        .firstWhere((MediaCollectionRow r) => r.id == id);
    return (db, row);
  }

  /// 挂一个真页面 context 打开被测弹窗，返回收集到的回调证据。
  Future<_Probe> pumpAndOpen(
    WidgetTester tester, {
    required FushiDatabase db,
    required MediaCollectionRow collection,
    required bool injectDeleteMembers,
    String? localFilesSubtitle,
    String? statisticsSubtitle,
    List<DialogListAction> extraListActions = const <DialogListAction>[],
    ImageProvider? coverImage,
  }) async {
    final _Probe probe = _Probe();
    final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navKey;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navKey,
          home: Scaffold(
            body: Builder(
              builder: (BuildContext ctx) => TextButton(
                onPressed: () => showCollectionContextDialog(
                  context: ctx,
                  db: db,
                  collection: collection,
                  onOpenDetail: () => probe.openedDetail = true,
                  onChanged: () => probe.changedCount++,
                  onDeleteMembersMedia: injectDeleteMembers
                      ? (
                          List<MediaCollectionItemRow> members,
                          bool deleteLocalFiles,
                          bool deleteStatistics,
                        ) async {
                          probe.deletedMembers = members
                              .map((MediaCollectionItemRow m) => m.entryKey)
                              .toList();
                          probe.deleteLocalFiles = deleteLocalFiles;
                          probe.deleteStatistics = deleteStatistics;
                        }
                      : null,
                  deleteMembersCheckboxLabel: injectDeleteMembers
                      ? t.delete_collection_also_books
                      : null,
                  deleteMembersLocalFilesSubtitle: localFilesSubtitle,
                  deleteMembersStatisticsSubtitle: statisticsSubtitle,
                  extraListActions: extraListActions,
                  coverImage: coverImage,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return probe;
  }

  /// 点菜单里的「删除合集」危险动作 → 进确认框。菜单项渲染成分段分组行
  /// （InkWell，2026-10-04 起危险动作与列表动作同一形态、error 色），确认框的
  /// 确认键是 isDestructiveAction 的 FilledButton，两者同文案不同控件，各自按
  /// 控件类型定位就不会认错。
  Future<void> tapDeleteAction(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(InkWell, t.delete_collection).first);
    await tester.pumpAndSettle();
  }

  /// 点确认框里的「删除合集」确认键（销毁按钮 = FilledButton）。
  Future<void> tapConfirm(WidgetTester tester) async {
    // 二级勾选展开后确认框比 800x600 默认窗口高：内容区可滚动，确认键在
    // 滚动区底部，先滚到可见再点（与用户滑到底再确认同一路径）。
    final Finder confirm = find.widgetWithText(
      FilledButton,
      t.delete_collection,
    );
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
  }

  testWidgets('删合集不勾选：只解散容器，成员本体回调一次都不调', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );

    await tapDeleteAction(tester);
    // 有成员 + 注入了删成员回调 → 确认框必须给出勾选行（默认不勾）。
    expect(
      find.text(t.delete_collection_also_books),
      findsOneWidget,
      reason: '有成员且调用方支持删本体时必须提供勾选，否则用户无从选择。',
    );

    await tapConfirm(tester);

    // 成员本体一条没删；合集容器已解散；页面被通知刷新。
    expect(probe.deletedMembers, isNull, reason: '不勾选绝不能删成员媒体本体。');
    expect(await db.getAllMediaCollections(), isEmpty);
    expect(probe.changedCount, 1);
  });

  // BUG-5889：成员只在其它设备上的合集（合集同步透传落的行），删掉它会经同步把
  // 其它设备上的这个合集一并删掉——确认框必须写明；本机也没有成员本体可连带删。
  testWidgets('本机一个成员都没有的合集：确认框写明会同步删除其它设备上的合集，无连带删勾选', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int id = await db.createMediaCollection('remote-only');
    await db.addToCollection(id, MediaKind.epub, 'not-here-1');
    await db.addToCollection(id, MediaKind.epub, 'not-here-2');
    final MediaCollectionRow collection = (await db.getMediaCollectionById(
      id,
    ))!;
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );

    await tapDeleteAction(tester);
    expect(
      find.textContaining(t.delete_collection_remote_only_warning),
      findsOneWidget,
    );
    expect(find.text(t.delete_collection_also_books), findsNothing);

    await tapConfirm(tester);
    expect(probe.deletedMembers, isNull);
    expect(await db.getAllMediaCollections(), isEmpty);
  });

  testWidgets('成员在本机的合集：确认框不出「同步删除其它设备」提示', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );
    await tapDeleteAction(tester);
    expect(
      find.textContaining(t.delete_collection_remote_only_warning),
      findsNothing,
    );
  });

  testWidgets('删合集勾选「连同成员一起删」：先删成员本体再解散容器', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );

    await tapDeleteAction(tester);
    // 勾选行整行可点（Checkbox 本身 IgnorePointer）。
    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    await tapConfirm(tester);

    // 成员快照在解散容器之前取得——否则 deleteMediaCollection 清完引用行就取不到了。
    expect(probe.deletedMembers, <String>['book-1', 'book-2']);
    expect(await db.getAllMediaCollections(), isEmpty);
    expect(probe.changedCount, 1);
  });

  // ── 二级勾选「同时删除本地文件」：删库里的条目 ≠ 删磁盘上的原件 ─────────────
  // 这两个决定必须分开落地。压成一行文案（旧实现「同时删除其中的视频（保留你的
  // 原始视频文件）」）等于替用户把后一个决定定死，用户没有任何入口删原件。

  testWidgets('二级勾选未提供：勾主选也不出现「同时删除本地文件」，回调收到 false', (
    WidgetTester tester,
  ) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );

    await tapDeleteAction(tester);
    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    expect(
      find.text(t.delete_local_files),
      findsNothing,
      reason: '调用方没给本机原件文案 = 该域没有可删的原件，不许摆兑现不了的开关。',
    );

    await tapConfirm(tester);
    expect(probe.deleteLocalFiles, isFalse);
  });

  testWidgets('「同时删除统计数据」同款纪律：主勾选之下才出现，默认不勾，勾了才回调 true', (
    WidgetTester tester,
  ) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
      statisticsSubtitle: t.delete_statistics_video_desc,
    );

    await tapDeleteAction(tester);
    expect(
      find.text(t.delete_statistics),
      findsNothing,
      reason: '主勾选没勾 = 成员本体都不删，统计更无从谈起。',
    );

    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    expect(find.text(t.delete_statistics), findsOneWidget);
    // 默认不勾：此时确认 → false。统计是与「条目还在不在库里」正交的另一类事实，
    // 默认值必须站在保留那一侧。
    await tapConfirm(tester);
    expect(probe.deleteStatistics, isFalse);
  });

  testWidgets('勾上「同时删除统计数据」→ 回调收到 deleteStatistics=true，且与删本地文件正交', (
    WidgetTester tester,
  ) async {
    // 主勾选 + 两个二级勾选在 800x600 默认测试窗口里会溢出，点击落到被遮挡的行上。
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
      localFilesSubtitle: t.delete_local_files_video_desc,
      statisticsSubtitle: t.delete_statistics_video_desc,
    );

    await tapDeleteAction(tester);
    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.delete_statistics));
    await tester.pumpAndSettle();
    await tapConfirm(tester);

    expect(probe.deleteStatistics, isTrue);
    expect(probe.deleteLocalFiles, isFalse, reason: '两个二级勾选正交：删统计不代表删磁盘原件');
  });

  testWidgets('二级勾选只在主勾选之下出现，勾上后回调收到 deleteLocalFiles=true', (
    WidgetTester tester,
  ) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
      localFilesSubtitle: t.delete_local_files_video_desc,
    );

    await tapDeleteAction(tester);
    expect(
      find.text(t.delete_local_files),
      findsNothing,
      reason: '主勾选没勾 = 成员本体都不删，磁盘原件更无从谈起。',
    );

    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    expect(find.text(t.delete_local_files), findsOneWidget);
    await tester.tap(find.text(t.delete_local_files));
    await tester.pumpAndSettle();
    await tapConfirm(tester);

    expect(probe.deletedMembers, <String>['book-1', 'book-2']);
    expect(
      probe.deleteLocalFiles,
      isTrue,
      reason: '勾了「同时删除本地文件」就必须把这个判据交给调用方，否则原件永远删不掉。',
    );
  });

  testWidgets('取消主勾选会复位二级勾选：重新勾主选时不得留着看不见的 true', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
      localFilesSubtitle: t.delete_local_files_video_desc,
    );

    await tapDeleteAction(tester);
    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.delete_local_files));
    await tester.pumpAndSettle();
    // 反悔：取消主勾选（二级行随之消失），再勾回来。
    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.delete_collection_also_books));
    await tester.pumpAndSettle();
    await tapConfirm(tester);

    expect(probe.deletedMembers, <String>['book-1', 'book-2']);
    expect(
      probe.deleteLocalFiles,
      isFalse,
      reason: '隐藏着的 true 会在用户下次勾主选时静默删掉磁盘原件。',
    );
  });

  testWidgets('取消确认框：合集与成员都不动，页面也不刷新', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );

    await tapDeleteAction(tester);
    await tester.tap(find.widgetWithText(TextButton, t.dialog_cancel));
    await tester.pumpAndSettle();

    expect(probe.deletedMembers, isNull);
    expect((await db.getAllMediaCollections()).length, 1);
    expect(await db.getCollectionItems(collection.id), hasLength(2));
    expect(probe.changedCount, 0);
  });

  testWidgets('调用方未注入删成员回调：确认框不给勾选（不许暗示能删本体）', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: false,
    );

    await tapDeleteAction(tester);
    expect(find.text(t.delete_collection_also_books), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('空合集：即使注入了删成员回调也不给勾选（无成员可删）', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection(withMembers: false);
    await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );

    await tapDeleteAction(tester);
    expect(find.byType(Checkbox), findsNothing);
  });

  // 2026-10-04：合集菜单此前没有封面块，一眼认不出是哪个合集。传入图源时画前景
  // contain 封面卡；不传则不画封面块。2026-10-25 重设计起不再垫同图模糊（库页
  // 定版「不要封面模糊背景」）。
  testWidgets('coverImage：画出封面块，不传则没有封面块，且不垫模糊', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();

    await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: false,
    );
    expect(find.byType(Image), findsNothing);
    Navigator.of(tester.element(find.byType(MediaItemDialogFrame))).pop();
    await tester.pumpAndSettle();

    await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: false,
      coverImage: MemoryImage(Uint8List.fromList(const <int>[0])),
    );
    // 只有前景封面一张，不垫模糊背景。前景封面外有一层 NSFW 模糊（拍板台
    // w04vrhUAaX，层恒在、只有 NSFW 合集才启用），这里合集没标，不得生效。
    expect(find.byType(Image), findsOneWidget);
    expect(
      find.byWidgetPredicate((Widget w) => w is ImageFiltered && w.enabled),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶部主按钮 = 打开详情（不写库、不触发 onChanged）', (WidgetTester tester) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: true,
    );

    await tester.tap(find.text(t.collection_view_all));
    await tester.pumpAndSettle();

    expect(probe.openedDetail, isTrue);
    expect(probe.changedCount, 0);
    expect((await db.getAllMediaCollections()).length, 1);
  });

  testWidgets('一键整理「按名称」：重排落盘 sortIndex 并通知页面刷新', (WidgetTester tester) async {
    // 成员按 book-2 → book-1 的乱序加入；两本书无 epub 行 → 排序元数据按
    // (entryKey, 0) 兜底，标题即 entryKey，「按名称」应重排为 book-1 → book-2。
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int id = await db.createMediaCollection('collection-sort');
    await db.addToCollection(id, MediaKind.epub, 'book-2');
    await db.addToCollection(id, MediaKind.epub, 'book-1');
    final MediaCollectionRow collection = (await db.getAllMediaCollections())
        .firstWhere((MediaCollectionRow r) => r.id == id);
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: false,
    );

    await revealItemMenuAction(tester, t.collection_sort_by_title);
    expect(find.text(t.collection_sort_by_title), findsOneWidget);
    expect(find.text(t.collection_sort_by_imported), findsOneWidget);
    await tester.tap(find.text(t.collection_sort_by_title));
    await tester.pumpAndSettle();

    final List<MediaCollectionItemRow> rows = await db.getCollectionItems(id);
    expect(
      rows.map((MediaCollectionItemRow r) => r.entryKey).toList(),
      <String>['book-1', 'book-2'],
      reason: '「按名称」必须真写穿 sortIndex（与详情页 AppBar 排序同一实现）。',
    );
    expect(probe.changedCount, 1, reason: '排序落盘后必须通知页面重载合集行。');
  });

  testWidgets('extraListActions：媒体特有项渲染、先关弹窗再执行、不触发 onChanged', (
    WidgetTester tester,
  ) async {
    final (FushiDatabase db, MediaCollectionRow collection) =
        await buildCollection();
    bool ran = false;
    final _Probe probe = await pumpAndOpen(
      tester,
      db: db,
      collection: collection,
      injectDeleteMembers: false,
      extraListActions: <DialogListAction>[
        DialogListAction(
          label: 'extra-action',
          icon: Icons.image_search,
          onPressed: () => ran = true,
        ),
      ],
    );

    await tester.tap(find.text('extra-action'));
    await tester.pumpAndSettle();

    expect(ran, isTrue, reason: '注入项点击后必须执行调用方回调。');
    expect(
      find.text(t.rename_collection),
      findsNothing,
      reason: '对话框统一负责先关自身再执行注入回调。',
    );
    expect(probe.changedCount, 0, reason: '注入项本身不写库，不得触发 onChanged。');
  });

  // ---------------------------------------------------------------------------
  // 三库页接线对账（源码扫描）：合集菜单只有一份实现，但「删成员本体」这条支线
  // 靠调用方注入。书/视频注入（勾选文案按媒体域给）；游戏**刻意不注入**——
  // 游戏合集删除只解散容器、绝不连带删游戏（游戏本体是用户安装目录，从库移除
  // 走游戏卡菜单「移除」；用户 2026-07-28 拍板恢复纯解散，撤掉勾选）。
  // ---------------------------------------------------------------------------
  group('三库页合集菜单接线对账', () {
    const Map<String, String> pagesWithDeleteMembers = <String, String>{
      'lib/src/pages/implementations/reader_fushi_history_page.dart':
          't.delete_collection_also_books',
      'lib/src/pages/implementations/home_video_page.dart':
          't.delete_collection_also_videos',
    };

    pagesWithDeleteMembers.forEach((String path, String checkboxLabel) {
      test('$path 走统一合集菜单并注入删成员本体支线', () {
        final String src = File(path).readAsStringSync();
        expect(
          src,
          contains('showCollectionContextDialog('),
          reason: '合集入口的右键/长按菜单必须走唯一实现，不许各页自建。',
        );
        expect(
          src,
          contains('onDeleteMembersMedia:'),
          reason: '漏注入 onDeleteMembersMedia = 该页删合集永远无法连成员一起删。',
        );
        expect(
          src,
          contains('deleteMembersCheckboxLabel: $checkboxLabel'),
          reason: '勾选文案必须按媒体域给，否则用户看不清会删掉什么。',
        );
      });
    });

    test('home_video_page：删成员走 deleteVideoBooksWithDecision 并给出删本地文件二级勾选', () {
      final String src = File(
        'lib/src/pages/implementations/home_video_page.dart',
      ).readAsStringSync();
      expect(
        src,
        contains('deleteMembersLocalFilesSubtitle:'),
        reason: '不注入本机原件文案 = 用户删合集时永远没有删原始视频文件的入口。',
      );
      expect(
        src,
        isNot(contains('repo.deleteVideoBookAndReclaimAssets(')),
        reason:
            '合集删成员必须走 deleteVideoBooksWithDecision：勾了「删本地文件」时'
            '要先让播放器放句柄（Windows 上不放就是 errno 32，盘上文件一个没少）、'
            '把做种文件标 skip，删完再对账下载任务。裸仓库调用绕过这整条纪律。',
      );
    });

    test('games_library_page 走统一合集菜单且**不**注入删成员本体（纯解散语义）', () {
      final String src = File(
        'lib/src/pages/implementations/games_library_page.dart',
      ).readAsStringSync();
      expect(
        src,
        contains('showCollectionContextDialog('),
        reason: '游戏合集入口同样走唯一实现。',
      );
      expect(
        src,
        isNot(contains('onDeleteMembersMedia:')),
        reason:
            '游戏合集删除只解散容器，绝不提供「连同游戏一起删」——游戏本体'
            '是用户安装目录，从库移除走卡菜单「移除」（2026-07-28 拍板）。',
      );
      expect(src, isNot(contains('delete_collection_also_games')));
    });
  });
}

/// 回调证据收集器（比一堆散落局部变量更好读）。
class _Probe {
  bool openedDetail = false;
  int changedCount = 0;
  List<String>? deletedMembers;

  /// 删成员回调收到的「连磁盘原件一起删」判据。null = 回调没被调过。
  bool? deleteLocalFiles;

  /// 删成员回调收到的「连统计一起删」判据。null = 回调没被调过。
  bool? deleteStatistics;
}
