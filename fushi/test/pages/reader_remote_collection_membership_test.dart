import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/media_collection_grid_detail_page.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/book_stream_overrides.dart';

/// 多端库联合视图 §2.3 任务10：远端书占位卡的合集归属。host 下发的
/// [RemoteBookInfo.collection] 经统一收养服务写入本地合集与占位成员；
/// 渲染按持久关系和顺序折叠，尊重本地墓碑及手动排序。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_remote_coll_book_pp',
    );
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
      try {
        pathProviderDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AppModel appModel;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_remote_coll_book_store',
    );
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildApp(RemoteBookClient client) => ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      completedEpubBookKeysOneShotOverride(),
      fushiBooksProvider.overrideWith(
        (ref, language) => Future<List<MediaItem>>.value(const <MediaItem>[]),
      ),
      srtBooksProvider.overrideWith(
        (ref) => Future<List<SrtBook>>.value(const <SrtBook>[]),
      ),
    ],
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: gridShellTheme(),
          builder: (BuildContext context, Widget? child) =>
              child ?? const SizedBox.shrink(),
          home: Scaffold(
            body: ReaderFushiHistoryPage(
              remoteBookSourcesLoader: () async => <RemoteBookClient>[client],
            ),
          ),
        ),
      ),
    ),
  );

  /// 合集格子（书架上合集的唯一形态；整行展开已移除）。
  Finder collectionCard(int cid) =>
      find.byKey(ValueKey<String>('reader_shelf_collection_card_$cid'));

  /// 点合集格子进详情页（成员在详情页里看 / 下载）。
  Future<void> openCollectionDetail(WidgetTester tester, int cid) async {
    await tester.tap(collectionCard(cid));
    await tester.pumpAndSettle();
    expect(
      find.byType(MediaCollectionGridDetailPage),
      findsOneWidget,
      reason: '前置：点合集格子进详情页',
    );
  }

  String safeKey(String title) =>
      sanitizeTtuFilename(title).replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  testWidgets('远端 DTO 不能绕过成员墓碑把移除的书折回合集', (WidgetTester tester) async {
    final int cid = await db.createMediaCollection('Removed series');
    await db.upsertCollectionItemAt(cid, 'epub', 'Removed book', 0);
    await db.removeFromCollectionRaw(cid, 'epub', 'Removed book');
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'Removed book',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'Removed series',
              collectionType: 'collection',
              sortIndex: 0,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    expect(await db.getCollectionItems(cid), isEmpty);
    final Finder card = find.byKey(
      const ValueKey<String>('remote_book_card_Removed_book'),
    );
    expect(card, findsOneWidget);
    expect(
      find.ancestor(of: card, matching: find.byType(SliverGrid)),
      findsOneWidget,
    );
  });

  testWidgets('远端无时间戳顺序不能覆盖本地手动排序的渲染', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final int cid = await db.createMediaCollection('Sorted series');
    await db.upsertCollectionItemAt(cid, 'epub', 'First', 0);
    await db.upsertCollectionItemAt(cid, 'epub', 'Second', 1);
    await db.reorderCollectionItems(cid, <CollectionMemberKey>[
      (mediaType: 'epub', entryKey: 'Second'),
      (mediaType: 'epub', entryKey: 'First'),
    ]);
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'First',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'Sorted series',
              collectionType: 'collection',
              sortIndex: 0,
            ),
          ),
          RemoteBookInfo(
            title: 'Second',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'Sorted series',
              collectionType: 'collection',
              sortIndex: 1,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    // 成员折进合集格子；顺序在详情页里看（默认手动序）。
    await openCollectionDetail(tester, cid);
    // 详情页默认按卷名排；切到「手动」才是本地保存的顺序。
    await tester.tap(
      find.byKey(const ValueKey<String>('collection_detail_sort')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('collection_detail_sort_manual')),
    );
    await tester.pumpAndSettle();
    final Finder first = find.byKey(
      const ValueKey<String>('remote_book_card_First'),
    );
    final Finder second = find.byKey(
      const ValueKey<String>('remote_book_card_Second'),
    );
    expect(tester.getTopLeft(second).dx, lessThan(tester.getTopLeft(first).dx));
  });

  testWidgets('远端书归属命中本地合集 → 占位卡折进该合集横排行', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int cid = await db.createMediaCollection(
      'MyShow',
      collectionType: 'collection',
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'Remote Vol2',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'MyShow',
              collectionType: 'collection',
              sortIndex: 1,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(collectionCard(cid), findsOneWidget, reason: '本地合集格子必须渲染');
    final Finder remoteCard = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Remote Vol2')}'),
    );
    expect(remoteCard, findsNothing, reason: '远端书归属命中本地合集 → 折进合集格子，不再是书架上的散卡');
    await openCollectionDetail(tester, cid);
    expect(remoteCard, findsOneWidget, reason: '远端占位书卡在合集详情页里渲染');
  });

  testWidgets('合集格子计数计入折进来的远端占位卡（旧口径只数本地成员显示 0）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 本地合集为空（0 本地成员），只有一本 host 下发、折进该合集的远端占位书。
    final int countCid = await db.createMediaCollection(
      'MyShow',
      collectionType: 'collection',
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'Remote Vol1',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'MyShow',
              collectionType: 'collection',
              sortIndex: 0,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    // 格子副行计数须诚实反映折进来的成员数（含远端占位）：1 册，不是本地 0 册。
    // 旧 localCount 口径会显示 0，与详情页里的 1 张远端卡割裂（BUG-790 书籍侧同款）。
    expect(collectionCard(countCid), findsOneWidget);
    expect(
      find.textContaining(t.shelf_collection_volume_count(n: 1)),
      findsOneWidget,
      reason: '合集格子计数须计入折进来的远端占位卡',
    );
    expect(
      find.textContaining(t.shelf_collection_volume_count(n: 0)),
      findsNothing,
      reason: '只数本地成员会显示 0，与所见 1 张远端卡割裂',
    );
  });

  testWidgets('远端目录建立缺失合集壳和未下载成员占位', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 本地无 'Ghost' 合集。
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'Orphan Book',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'Ghost',
              collectionType: 'collection',
              sortIndex: 0,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    final Finder remoteCard = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Orphan Book')}'),
    );
    final List<MediaCollectionRow> collections = await db
        .getAllMediaCollections();
    expect(collections, hasLength(1));
    expect(collections.single.name, 'Ghost');
    expect(
      (await db.getCollectionItems(collections.single.id)).single.entryKey,
      'Orphan Book',
    );
    expect(
      collectionCard(collections.single.id),
      findsOneWidget,
      reason: '不需要先跑完整同步，未下载条目也必须成组（书架上是合集格子）',
    );
    expect(remoteCard, findsNothing, reason: '成员折进格子，不是散卡');
    await openCollectionDetail(tester, collections.single.id);
    expect(remoteCard, findsOneWidget);
  });

  testWidgets('BUG-1699：旧 host 无归属 DTO 时复用已同步的透传成员行', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 用户把本地合集改名成 'RenamedShow'（host 仍叫 'MyShow'），合集同步已把
    // 透传成员行（键 = 对端 bookKey = title）落进本地 MediaCollectionItems。
    final int cid = await db.createMediaCollection(
      'RenamedShow',
      collectionType: 'collection',
    );
    await db.upsertCollectionItemAt(cid, 'epub', 'Remote Vol3', 0);

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(title: 'Remote Vol3', hasContent: true),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(collectionCard(cid), findsOneWidget);
    final Finder remoteCard = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Remote Vol3')}'),
    );
    expect(
      remoteCard,
      findsNothing,
      reason:
          'host 名解析不到时须回落已同步的本地归属救回，'
          '此前 continue 直接跳过兜底 → 散卡',
    );
    await openCollectionDetail(tester, cid);
    expect(remoteCard, findsOneWidget);
  });

  testWidgets('BUG-1699：合集同步落库后书架自动重组（无需下拉刷新/重启）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 首帧：本地无 'LateShow' 合集 → 远端占位卡散卡。
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(title: 'Late Vol1', hasContent: true),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    final Finder remoteCard = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Late Vol1')}'),
    );
    expect(
      find.ancestor(of: remoteCard, matching: find.byType(SliverGrid)),
      findsOneWidget,
      reason: '前置：合集未落库时占位卡在散卡网格',
    );

    // 模拟后台合集同步落库（任意写入者：互联 live / 云清单 / 备份导入）。
    final int cid = await db.createMediaCollection(
      'LateShow',
      collectionType: 'collection',
    );
    await db.upsertCollectionItemAt(cid, 'epub', 'Late Vol1', 0);
    // 合集表 watch 有 300ms 合并窗口，等它触发映射重载。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(collectionCard(cid), findsOneWidget, reason: '合集落库后无需任何手动刷新即渲染合集格子');
    expect(
      remoteCard,
      findsNothing,
      reason: '占位卡自动折进新落库的合集（BUG-1699 主诉：此前恒散卡直到重启）',
    );
  });

  testWidgets('合集详情页必须渲染远端占位成员（此前「行头 N 项、点进去只剩本地几本」）', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int cid = await db.createMediaCollection(
      'MyShow',
      collectionType: 'collection',
    );
    // 本地成员一本（详情页此前唯一能画出来的那种），远端占位一本。
    await db.upsertCollectionItemAt(cid, 'epub', 'Local Vol1', 0);

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'Remote Vol2',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'MyShow',
              collectionType: 'collection',
              sortIndex: 1,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    // 前置：收养服务已把远端成员行落库，详情页的 getCollectionItems 查得到它——
    // 丢卡不是「查不到行」，而是成员卡构造器本地找不到书就 return null。
    expect(<String>[
      for (final MediaCollectionItemRow r in await db.getCollectionItems(cid))
        r.entryKey,
    ], containsAll(<String>['Local Vol1', 'Remote Vol2']));

    await openCollectionDetail(tester, cid);

    final Finder detail = find.byType(MediaCollectionGridDetailPage);
    expect(detail, findsOneWidget, reason: '前置：「查看全部」进详情页');
    expect(
      find.descendant(
        of: detail,
        matching: find.byKey(
          ValueKey<String>('remote_book_card_${safeKey('Remote Vol2')}'),
        ),
      ),
      findsOneWidget,
      reason:
          '成员行在库里、书架行体也画了云角标占位卡，详情页却按「本地找不到就 '
          'return null」把它静默丢掉 → 合集内看不到任何远端数据',
    );
  });

  testWidgets('全员远端的合集：详情页不能显示「合集为空」', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int cid = await db.createMediaCollection(
      'GhostShow',
      collectionType: 'collection',
    );
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'Ghost Vol1',
            hasContent: true,
            collection: RemoteCollectionMembership(
              collectionName: 'GhostShow',
              collectionType: 'collection',
              sortIndex: 0,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await openCollectionDetail(tester, cid);

    expect(
      find.text(t.collection_empty),
      findsNothing,
      reason: '成员全是远端占位时旧实现把整组卡丢光 → 在客户端把非空合集判成空',
    );
    expect(
      find.byKey(ValueKey<String>('remote_book_card_${safeKey('Ghost Vol1')}')),
      findsOneWidget,
    );
  });

  testWidgets('「最近阅读」排序：远端占位卡按 host 下发的阅读时刻排，不再恒沉底', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 目录序 = [Stale, Fresh]，但 host 说 Fresh 才是最近读的那本。
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(title: 'Stale', hasContent: true),
          RemoteBookInfo(
            title: 'Fresh',
            hasContent: true,
            progressUpdatedAtMs: 1712345678000,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    final Finder stale = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Stale')}'),
    );
    final Finder fresh = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Fresh')}'),
    );
    expect(stale, findsOneWidget);
    expect(fresh, findsOneWidget);
    expect(
      tester.getTopLeft(fresh).dx,
      lessThan(tester.getTopLeft(stale).dx),
      reason:
          '远端占位卡此前恒用注入时编码的负数目录序当 recency，'
          '「最近阅读」档下等于完全没排序',
    );
  });

  testWidgets('「导入时间」排序：远端占位卡按 host 下发的入库时刻排', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await prefs.setShelfSortModeName('imported');

    // 目录序 = [Old, New]，入库时刻正好相反。
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(
            title: 'Old',
            hasContent: true,
            importedAt: 1000000000000,
          ),
          RemoteBookInfo(
            title: 'New',
            hasContent: true,
            importedAt: 1712345678000,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    final Finder oldCard = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Old')}'),
    );
    final Finder newCard = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('New')}'),
    );
    expect(oldCard, findsOneWidget);
    expect(newCard, findsOneWidget);
    expect(
      tester.getTopLeft(newCard).dx,
      lessThan(tester.getTopLeft(oldCard).dx),
      reason:
          'host 带了真入库戳就该按它排（与本地条目同一把尺子），'
          '不是恒按目录序钉在末尾',
    );
  });
}

class _ListFakeRemoteBookClient implements RemoteBookClient {
  _ListFakeRemoteBookClient(this._books);
  final List<RemoteBookInfo> _books;

  @override
  RemoteBookSourceKind get remoteSourceKind =>
      RemoteBookSourceKind.interconnect;

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async => _books;

  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    await destination.writeAsBytes(<int>[1]);
  }

  @override
  Future<RemoteBookProgress> remoteBookProgress(String bookKey) async =>
      RemoteBookProgress.empty;

  @override
  Future<void> putRemoteBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {}
}
