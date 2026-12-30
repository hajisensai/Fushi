// TODO-817 M1c MediaSourcesDialog widget 行为 + 源码守卫测试：
//  (1) 空扫描根仍显示 Fushi 互联；漫画**不再**在这里显示 Mokuro.moe（BUG-1431）。
//  (2) 预置 video 来源 -> 按 sortOrder 渲染 label/rootPath/统计文案。
//  (3) lastScanError != null -> 显示 media_source_scan_error。
//  (4) 移除来源 -> 确认对话框含 media_source_remove_keeps_media；确认后该来源消失，
//      且预置的 VideoBook 仍在（FK setNull，条目保留）。
//  (5) mediaKind='book' -> 统计文案用 media_source_count_book（N 本书）。
//  (6) 凭据红线源码守卫（TODO-1274）：网络凭据经 SourceLibraryCredentialStore 单独落库，
//      绝不作为列塞进来源行；configJson 的值只能来自 encodeSourceConfig（白名单剥离
//      password/privateKey）。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/media_sources_dialog.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/source_guard.dart';

import '../helpers/test_platform_services.dart';

FushiDatabase _memDb() => FushiDatabase.forTesting(
  NativeDatabase.memory(
    setup: (rawDb) => rawDb.execute('PRAGMA foreign_keys = ON'),
  ),
);

Future<void> _pumpDialog(
  WidgetTester tester,
  FushiDatabase db,
  String mediaKind,
) async {
  // 移除来源会顺带修正「默认下载来源」偏好（BUG-2755），所以装配真实偏好仓库。
  final AppModel appModel = AppModel(testPlatformServices())
    ..wireDatabaseForTesting(db)
    ..wireLocalAudioForTesting(
      prefsRepo: PreferencesRepository(db),
      databaseDirectory: Directory.systemTemp,
    );
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((ref) => appModel),
        platformServicesProvider.overrideWithValue(testPlatformServices()),
      ],
      child: MaterialApp(
        // 固定窄窗，避免 master-detail 宽窗分支（既往测试教训）。
        home: MediaQuery(
          data: const MediaQueryData(size: Size(420, 800)),
          child: Scaffold(
            body: MediaSourcesDialog(
              kind: SourceLibraryKind.tryParse(mediaKind)!,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<int> _seedSource(
  FushiDatabase db, {
  required String label,
  required String mediaKind,
  required String rootPath,
  int sortOrder = 0,
  int mediaCount = 0,
  DateTime? lastScannedAt,
  String? lastScanError,
}) {
  return db.insertMediaSource(
    MediaSourcesCompanion(
      label: Value(label),
      mediaKind: Value(mediaKind),
      transport: const Value('local'),
      rootPath: Value(rootPath),
      sortOrder: Value(sortOrder),
      mediaCount: Value(mediaCount),
      lastScannedAt: Value(lastScannedAt),
      lastScanError: Value(lastScanError),
      createdAt: Value(DateTime.now().millisecondsSinceEpoch),
    ),
  );
}

/// 插入一条归属 [sourceId] 的视频条目（TODO-1036 累计计数用）。
Future<void> _seedVideo(
  FushiDatabase db,
  String bookUid, {
  required int sourceId,
}) => db.upsertVideoBook(
  VideoBooksCompanion(
    bookUid: Value(bookUid),
    title: Value(bookUid),
    videoPath: Value(rootRegistry.toStored('/srv/$bookUid.mp4')),
    sourceId: Value(sourceId),
    importedAt: Value(DateTime.now().millisecondsSinceEpoch),
  ),
);

/// 插入一条归属 [sourceId] 的 EPUB 条目（TODO-1036 累计计数用）。
Future<void> _seedBook(
  FushiDatabase db,
  String bookKey, {
  required int sourceId,
}) => db.insertEpubBook(
  EpubBooksCompanion.insert(
    bookKey: bookKey,
    title: bookKey,
    epubPath: '/srv/$bookKey.epub',
    extractDir: rootRegistry.toStored('/srv/$bookKey'),
    chapterCount: 1,
    chaptersJson: '[]',
    importedAt: DateTime.now().millisecondsSinceEpoch,
    sourceId: Value(sourceId),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('empty scan-root list still shows Fushi Interconnect', (
    tester,
  ) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    await _pumpDialog(tester, db, 'video');
    expect(find.text('Fushi Interconnect'), findsOneWidget);
    expect(find.text('No sources yet'), findsNothing);
  });

  testWidgets('manga sources compose interconnect and every folder — 但不含在线站点', (
    tester,
  ) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    await _seedSource(
      db,
      label: 'Manga A',
      mediaKind: 'manga',
      rootPath: r'D:\manga\a',
      sortOrder: 0,
    );
    await _seedSource(
      db,
      label: 'Manga B',
      mediaKind: 'manga',
      rootPath: r'D:\manga\b',
      sortOrder: 1,
    );
    await _pumpDialog(tester, db, 'manga');

    expect(find.text('Fushi Interconnect'), findsOneWidget);
    // BUG-1431：mokuro.moe 是个网站，不是扫描根，已挪到「来源」视图的「漫画源」
    // 一节（`MokuroMoeSourceRow`），与扩展提供的在线源同级。这条反向锚防止它被
    // 重新塞回本地扫描根列表。
    expect(find.text('Mokuro.moe'), findsNothing);
    expect(find.text('Manga A'), findsOneWidget);
    expect(find.text(r'D:\manga\a'), findsOneWidget);
    expect(find.text('Manga B'), findsOneWidget);
    expect(find.text(r'D:\manga\b'), findsOneWidget);
  });

  testWidgets('video sources render label / rootPath / count + last scan', (
    tester,
  ) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    // TODO-1036：统计显示的是来源**累计拥有**的条目数（直接 COUNT video_books），
    // 不是 mediaCount（上次扫描新增数）。这里给 Anime 实插 2 条视频，mediaCount
    // 故意设成不一致的 68 来证明 UI 不再读 mediaCount。
    final int anime = await _seedSource(
      db,
      label: 'Anime',
      mediaKind: 'video',
      rootPath: '/srv/anime',
      sortOrder: 0,
      mediaCount: 68,
      lastScannedAt: DateTime(2026, 6, 25, 11, 27),
    );
    await _seedVideo(db, 'video/a1', sourceId: anime);
    await _seedVideo(db, 'video/a2', sourceId: anime);
    await _seedSource(
      db,
      label: 'Movies',
      mediaKind: 'video',
      rootPath: '/srv/movies',
      sortOrder: 1,
      mediaCount: 3,
    );
    await _pumpDialog(tester, db, 'video');

    expect(find.text('Anime'), findsOneWidget);
    // 诊断包导出收进行尾「⋯」菜单（M3E 行只留高频动作）：先打开菜单再找。
    await tester.tap(find.byKey(ValueKey<String>('media_source_menu_$anime')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(ValueKey<String>('video_scrape_diagnostic_export_$anime')),
      findsOneWidget,
    );
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    expect(find.text('/srv/anime'), findsOneWidget);
    expect(find.text('Movies'), findsOneWidget);
    // 统计文案用「N videos」（视频量词），N = 累计拥有数（2），不是 mediaCount(68)。
    expect(find.textContaining('2 videos'), findsOneWidget);
    expect(find.textContaining('68 videos'), findsNothing);
    expect(find.textContaining('Last scan 2026-06-25 11:27'), findsOneWidget);
  });

  testWidgets('scan error row shows scan-failed text', (tester) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    await _seedSource(
      db,
      label: 'Broken',
      mediaKind: 'video',
      rootPath: '/srv/broken',
      lastScanError: 'boom',
    );
    await _pumpDialog(tester, db, 'video');
    expect(find.text('Scan failed'), findsOneWidget);
  });

  testWidgets('remove confirms, keeps imported media (FK setNull)', (
    tester,
  ) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    final int sid = await _seedSource(
      db,
      label: 'Anime',
      mediaKind: 'video',
      rootPath: '/srv/anime',
    );
    // 归属本来源的视频条目。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/owned'),
        title: const Value('Owned'),
        videoPath: Value(rootRegistry.toStored('/srv/anime/owned.mp4')),
        sourceId: Value(sid),
        importedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    await _pumpDialog(tester, db, 'video');

    // 行尾「⋯」菜单 -> 移除 -> 确认对话框。
    await tester.tap(find.byKey(ValueKey<String>('media_source_menu_$sid')));
    await tester.pumpAndSettle();
    // 菜单项多过一屏时在菜单里滚动。
    final Finder remove = find.byKey(
      ValueKey<String>('media_source_remove_$sid'),
    );
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(
      find.text('Removing a source does not delete imported media.'),
      findsOneWidget,
    );

    // 确认（弹窗有两个「Remove source」文本：标题 + 确认按钮，点最后一个）。
    await tester.tap(find.text('Remove source').last);
    await tester.pumpAndSettle();

    // 来源消失，但视频条目仍在（sourceId 被置 NULL）。
    final List<MediaSourceRow> sources = await db.getAllMediaSources();
    expect(sources, isEmpty);
    final VideoBookRow? video = await db.getVideoBookByBookUid('video/owned');
    expect(video, isNotNull, reason: 'media must survive source removal');
    expect(video!.sourceId, isNull, reason: 'FK setNull detaches the source');
  });

  testWidgets('book mediaKind uses book count phrase (cumulative, not '
      'mediaCount)', (tester) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    // TODO-1036：mediaCount=12（上次扫描新增）但实际只有 3 本归属本来源，UI 必须
    // 显示累计 3，不是 12（重扫已全导入的来源 mediaCount 会回落 0）。
    final int novels = await _seedSource(
      db,
      label: 'Novels',
      mediaKind: 'book',
      rootPath: '/srv/novels',
      mediaCount: 12,
    );
    await _seedBook(db, 'N1', sourceId: novels);
    await _seedBook(db, 'N2', sourceId: novels);
    await _seedBook(db, 'N3', sourceId: novels);
    await _pumpDialog(tester, db, 'book');
    expect(find.textContaining('3 books'), findsOneWidget);
    expect(find.textContaining('12 books'), findsNothing);
  });

  // 拍板 design-arch-audiobook-kind（选 a）：有声书文件夹是书库模块的第二种来源。书来源
  // 对话框按模块列出两种来源（各按自己的种类计数），「添加来源」里多一项「有声书文件夹」。
  testWidgets('book dialog lists audiobook sources with their own count and '
      'offers an audiobook folder in add source', (tester) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    final int novels = await _seedSource(
      db,
      label: 'Novels',
      mediaKind: 'book',
      rootPath: '/srv/novels',
      sortOrder: 1,
    );
    final int listening = await _seedSource(
      db,
      label: 'Listening',
      mediaKind: 'audiobook',
      rootPath: '/srv/audiobooks',
    );
    await _seedBook(db, 'N1', sourceId: novels);
    await _seedBook(db, 'A1', sourceId: listening);
    await _seedBook(db, 'A2', sourceId: listening);
    await _pumpDialog(tester, db, 'book');
    expect(find.text('Novels'), findsOneWidget);
    expect(find.text('Listening'), findsOneWidget);
    // sortOrder 跨种类排：有声书来源（0）在书来源（1）前面。
    expect(
      tester.getTopLeft(find.text('Listening')).dy,
      lessThan(tester.getTopLeft(find.text('Novels')).dy),
    );
    expect(find.textContaining('1 books'), findsOneWidget);
    expect(find.textContaining('2 audiobooks'), findsOneWidget);

    await tester.tap(find.text('Add source'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('media-source-add-local')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-source-add-network')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-source-add-local-audiobook')),
      findsOneWidget,
    );
    // 有声书来源只收本地文件夹（种类登记 networkTransports 为空），没有网络项。
    expect(
      find.byKey(const ValueKey<String>('media-source-add-network-audiobook')),
      findsNothing,
    );
    expect(find.text('Audiobook folder'), findsOneWidget);
  });

  // BUG-513：用户点「重新扫描」后关闭对话框（State dispose、ProviderScope 随路由销毁），
  // 扫描完成的 finally 若再 `ref.read(appProvider)` 会抛
  // `Bad state: No ProviderScope found`（release 下 InheritedWidget 查找返回 null）。
  // 根因修复把数据库引用在 initState（ProviderScope 必然存活）捕获成 late final
  // 字段，之后所有 async gap 恢复后只用该字段，绝不再 `ref.read`。
  //
  // 行为烟囱测试：扫描 in-flight 时把对话框整棵换出树（dispose），排空扫描 future
  // 后不得抛异常。真正把不变量钉死的是下方源码守卫（`ref.` 只允许出现在 initState）。
  testWidgets('rescan then dispose dialog mid-scan drains without throwing', (
    tester,
  ) async {
    final FushiDatabase db = _memDb();
    await db.prefsCore.load();
    addTearDown(db.close);
    await _seedSource(
      db,
      label: 'Ghost',
      mediaKind: 'video',
      rootPath: '/nonexistent/m1c_bug513',
    );
    final AppModel appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db);

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((ref) => appModel),
          platformServicesProvider.overrideWithValue(testPlatformServices()),
        ],
        child: MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(420, 800)),
            child: Scaffold(
              body: MediaSourcesDialog(kind: SourceLibraryKind.video),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 点「重新扫描」启动 async _rescan（此刻 State 仍 mounted）。
    await tester.tap(find.byTooltip('Rescan'));
    await tester.pump(); // 让 _rescan 起步进入 await（scan 尚未完成）。

    // 扫描 in-flight 时把对话框整棵换出树 -> State dispose。
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpAndSettle();

    expect(
      tester.takeException(),
      isNull,
      reason: 'mid-scan dispose must not surface an exception (BUG-513)',
    );
  });

  // BUG-513 源码守卫：数据库/provider 引用只允许在 initState 里 `ref.read` 一次并
  // 缓存进字段；任何 async 方法（尤其 _rescan 的 finally）跨 async gap 再 `ref.*`，
  // 对话框已被关闭/dispose 后就会抛 `No ProviderScope found`。把不变量钉死在源码层，
  // 比脆弱的时序型 widget 测试更能防复发。
  group('BUG-513 no ref access after initState (captured _db field)', () {
    late String src;
    setUpAll(() {
      // 实现体已从对话框文件搬到 [MediaSourcesView]（对话框与库页「来源」视图共用
      // 同一份行为），守卫因此跟着扫内容体文件；断言逐条不变。
      src = File(
        'lib/src/pages/implementations/media_sources_view.dart',
      ).readAsStringSync();
    });

    test('_db is a captured field, not a per-call ref.read getter', () {
      // 修复前是 `FushiDatabase get _db => ref.read(appProvider).database;`。
      expect(
        src.contains('get _db =>'),
        isFalse,
        reason: 'a getter re-reads ref on every async-gap access (BUG-513)',
      );
      expect(
        src.contains('late final FushiDatabase _db'),
        isTrue,
        reason: 'database must be captured once in initState',
      );
    });

    test('every ref.read/watch/listen sits inside initState', () {
      // 注释与字符串字面量都掩成等长空白（共享 helper）：注释里提到 ref.read 不
      // 误报，串里的花括号也不会把 initState 的深度计数带偏。原实现按行
      // replaceAll(RegExp('//.*'))，块注释和串里的 // 两个方向都漏。
      final List<String> lines = const LineSplitter().convert(
        maskCommentsAndStrings(src),
      );
      final RegExp refAccess = RegExp(r'\bref\.(read|watch|listen)\b');
      final RegExp initStart = RegExp(r'void\s+initState\s*\(\s*\)');
      bool inInit = false;
      int depth = 0;
      for (final String line in lines) {
        if (!inInit && initStart.hasMatch(line)) {
          inInit = true;
          depth = 0;
        }
        if (inInit) {
          depth += '{'.allMatches(line).length;
          depth -= '}'.allMatches(line).length;
        }
        if (refAccess.hasMatch(line)) {
          expect(
            inInit,
            isTrue,
            reason:
                'ref.* outside initState re-reads a possibly-disposed '
                'ProviderScope across async gaps (BUG-513): "$line"',
          );
        }
        if (inInit && depth <= 0 && line.contains('}')) {
          inInit = false;
        }
      }
    });
  });

  group('credential red-line source guard', () {
    late String src;
    setUpAll(() {
      // 实现体已从对话框文件搬到 [MediaSourcesView]（对话框与库页「来源」视图共用
      // 同一份行为），守卫因此跟着扫内容体文件；断言逐条不变。移除来源的落库步骤
      // （含凭据清除）收进 removeSourceLibrary（BUG-2755），两份一起扫。
      src =
          File(
            'lib/src/pages/implementations/media_sources_view.dart',
          ).readAsStringSync() +
          File(
            'lib/src/media/source_library/source_library_removal.dart',
          ).readAsStringSync();
    });

    test('source removal goes through removeSourceLibrary', () {
      expect(
        File(
          'lib/src/pages/implementations/media_sources_view.dart',
        ).readAsStringSync().contains('removeSourceLibrary('),
        isTrue,
        reason: '视图移除来源必须走 removeSourceLibrary（凭据与下载引用一起处理）',
      );
    });

    test(
      'secrets go through SourceLibraryCredentialStore, not the source row',
      () {
        // TODO-1274: 网络凭据经 SourceLibraryCredentialStore 单独落 Preferences（base64），
        // 绝不作为列塞进 insertMediaSource 的 MediaSourcesCompanion。
        expect(
          src.contains('SourceLibraryCredentialStore'),
          isTrue,
          reason: '网络凭据必须走独立凭据存储',
        );
        expect(
          src.contains('.saveSecret('),
          isTrue,
          reason: '新增网络来源必须调 saveSecret 存凭据',
        );
        expect(src.contains('.deleteSecret('), isTrue, reason: '移除来源必须清除对应凭据');
        // 密码/私钥绝不作为 drift 列写进来源行（表里也根本没有这些列）。
        expect(
          RegExp(r'password:\s*Value\(').hasMatch(src),
          isFalse,
          reason: '密码绝不作为列写进来源行',
        );
        expect(
          RegExp(r'privateKey:\s*Value\(').hasMatch(src),
          isFalse,
          reason: '私钥绝不作为列写进来源行',
        );
      },
    );

    test('configJson value only ever comes from encodeSourceConfig', () {
      // 网络分支确会传 configJson，但其值必须是 encodeSourceConfig(...) 的输出——
      // 该白名单只保留 host/port/username/useTls，剥离 password/privateKey（见
      // media_source_util_test 的红线用例），绝不手工把明文凭据拼进 JSON。
      expect(
        src.contains('encodeSourceConfig('),
        isTrue,
        reason: 'configJson 必须由白名单编码器生成',
      );
      expect(
        src.contains('configJson: Value(configJson)'),
        isTrue,
        reason: '只把 encodeSourceConfig 的结果作为 configJson 落库',
      );
    });

    test('uses FushiReorderableColumn, not SDK ReorderableListView', () {
      expect(src.contains('FushiReorderableColumn'), isTrue);
      expect(src.contains('ReorderableListView('), isFalse);
    });

    test(
      'webdav transport wired: segment + WebDavSyncBackend test connection',
      () {
        // TODO-1274: WebDAV 作为第三种网络传输接入——transport 集含 webdav（书/漫画
        // 四选、视频去掉 FTP，见 _networkTransports），测试连接复用 sync 子系统的
        // WebDavSyncBackend（PROPFIND 探活），凭据仍走 saveSecret（上面的红线守卫
        // 覆盖），绝不作为列写进来源行。
        // transport 集的真相源是种类登记 [SourceLibraryKind.networkTransports]（导入页
        // 网络共享块的说明也从它派生），来源页只转发——这里钉转发 + 直接测登记的取值。
        expect(
          src.contains('widget.kind.networkTransports'),
          isTrue,
          reason: '来源页的 transport 集必须取自种类登记',
        );
        for (final SourceLibraryKind kind in <SourceLibraryKind>[
          SourceLibraryKind.book,
          SourceLibraryKind.manga,
        ]) {
          expect(kind.networkTransports, <String>[
            'sftp',
            'ftp',
            'webdav',
            'alist',
          ], reason: '书/漫画的网络来源 transport 集必须提供 SFTP/FTP/WebDAV/AList 四选');
        }
        expect(SourceLibraryKind.video.networkTransports, <String>[
          'sftp',
          'webdav',
          'alist',
        ], reason: '视频网络来源必须收窄到 SFTP/WebDAV/AList（FTP 读不了区间不可 seek）');
        expect(
          src.contains('WebDavSyncBackend.instance.testConnection'),
          isTrue,
          reason: 'WebDAV 测试连接必须复用 sync 的 WebDavSyncBackend',
        );
      },
    );

    test(
      'deletion goes through deleteMediaSource (FK setNull keeps media)',
      () {
        expect(src.contains('deleteMediaSource'), isTrue);
        expect(src.contains('deleteVideoBook'), isFalse);
        expect(src.contains('deleteEpubBook'), isFalse);
      },
    );
  });
}
