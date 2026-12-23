import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/sync/interconnect_book_progress_sync.dart';
import 'package:fushi/src/sync/interconnect_playback_position_sync.dart';
import 'package:fushi/src/sync/playback_position_conflict_dialog.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_peer_gap_ui.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:fushi_engine/sync/aggregate_sync_owner.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart'
    show
        AggregateRemoteEndpointMissing,
        AggregateRemoteRead,
        AggregateRemoteSnapshot;
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_compare_dialog.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/interconnect_legacy_host_scope.dart';
import 'interconnect_role_fixture.dart';
import '../../../packages/fushi_core/test/support/audiobook_state_seams.dart';

/// BUG-2506：互联通道的冲突对比弹窗此前只看 host 上的 WebDAV 文件箱
/// （`progress_*.json`，client 自己写、host 从不读回），永远看不到「host DB 与本机
/// 的分歧」，也解决不了它。现在互联 live 行按 host DB 进度 + 位置基线三方判定，
/// Apply 经 live 端点落地。本测试用一个只实现 live 端点的假互联后端驱动真弹窗。
FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// 一章 1000 字：normCharOffset 0..10000 线性对应阅读分数。
const String _chaptersJson = '[{"characters":1000}]';

class _FakeInterconnectBackend extends InterconnectSyncBackend
    with LegacyInterconnectHostScope {
  _FakeInterconnectBackend({required this.hostProgress})
    : super.withProbe((String url, String token) async => true);

  /// host DB 里各书的进度（bookKey → 进度；不在表里 = host 无记录）。
  final Map<String, RemoteBookProgress> hostProgress;

  /// client PUT 上来的进度（bookKey → 最后一次）。
  final Map<String, RemoteBookProgress> putProgress =
      <String, RemoteBookProgress>{};

  /// 让接下来 N 次 live 进度 GET 抛错（模拟加载期一次网络失败）。
  int failRemoteProgressReads = 0;

  // ── live 端点（本测试的主角）──────────────────────────────────────
  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async => <RemoteBookInfo>[
    for (final String key in hostProgress.keys)
      RemoteBookInfo(title: key, hasContent: true, bookKey: key),
  ];

  /// 书级进度 GET 的次数（不参与书级同步的行不得碰书级端点，BUG-5359）。
  int bookProgressReads = 0;

  @override
  Future<RemoteBookProgress> remoteBookProgress(String bookKey) async {
    bookProgressReads++;
    if (failRemoteProgressReads > 0) {
      failRemoteProgressReads -= 1;
      throw StateError('host unreachable');
    }
    return hostProgress[bookKey] ?? RemoteBookProgress.empty;
  }

  @override
  Future<void> putRemoteBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {
    putProgress[bookKey] = progress;
    // 与真 host 同语义：取较新落库。
    final RemoteBookProgress current =
        hostProgress[bookKey] ?? RemoteBookProgress.empty;
    // 与真 host 同一判定（`putBookProgress` 即无前置条件的 `resolveRegisterWrite`）。
    hostProgress[bookKey] = resolveRegisterWrite(
      kBookProgressRegister,
      current: current,
      incoming: progress,
      expected: null,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    ).next;
  }

  /// host 有声书清单与断点（bookKey → 断点）。
  final List<RemoteAudiobookInfo> hostAudiobooks = <RemoteAudiobookInfo>[];
  final Map<String, ({int positionMs, int updatedAtMs})> hostAudioPositions =
      <String, ({int positionMs, int updatedAtMs})>{};
  final Map<String, ({int positionMs, int updatedAtMs})> putAudioPositions =
      <String, ({int positionMs, int updatedAtMs})>{};

  /// host 聚合快照（null = 老 host 无端点）；PUT 上来的合并结果写回这里。会走「应用」
  /// 的用例要明说 host 有没有这个端点：没有时统计记「对端版本过旧」。
  AggregateSnapshot? hostAggregate;
  int aggregatePuts = 0;
  int aggregateGets = 0;

  @override
  Future<List<RemoteAudiobookInfo>> listRemoteAudiobooks() async =>
      hostAudiobooks;

  @override
  Future<({int positionMs, int updatedAtMs})> remoteAudiobookPosition(
    String bookKey,
  ) async => hostAudioPositions[bookKey] ?? (positionMs: 0, updatedAtMs: 0);

  @override
  Future<void> putRemoteAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) async {
    putAudioPositions[bookKey] = (
      positionMs: positionMs,
      updatedAtMs: updatedAtMs,
    );
    hostAudioPositions[bookKey] = putAudioPositions[bookKey]!;
  }

  @override
  Future<AggregateRemoteRead> getRemoteAggregateBody({
    String? ifNoneMatch,
  }) async {
    aggregateGets++;
    final AggregateSnapshot? snapshot = hostAggregate;
    return snapshot == null
        ? const AggregateRemoteEndpointMissing()
        : AggregateRemoteSnapshot(encodeAggregateWireJson(snapshot.toJson()));
  }

  @override
  Future<AggregatePushReceipt?> putRemoteAggregateBody(
    Uint8List body, {
    String? heldEtag,
  }) async {
    aggregatePuts++;
    return null;
  }

  // ── 会话面（弹窗 _load / Apply 会碰到；互联后端没有文件箱那一半）──
  @override
  Future<bool> get isAuthenticated async => true;
  @override
  Future<String> findOrCreateRootFolder() async => 'root';
  @override
  Future<String> ensureNamespace(String name) async => name;
  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async =>
      const <AssetEntry>[];
  @override
  void clearCache() {}
}

Future<EpubBookRow> _seedBook(FushiDatabase db, String title) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: title,
      title: title,
      epubPath: '/fake/$title.epub',
      extractDir: rootRegistry.toStored('/fake/$title'),
      chapterCount: 1,
      chaptersJson: _chaptersJson,
      importedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );
  return (await db.getAllEpubBooks()).firstWhere((b) => b.title == title);
}

Future<void> _seedPosition(
  FushiDatabase db,
  String bookUid, {
  required int norm,
  required int updatedAt,
}) => db.upsertReaderPosition(
  ReaderPositionsCompanion(
    bookUid: Value(bookUid),
    sectionIndex: const Value(0),
    normCharOffset: Value(norm),
    charOffset: const Value(-1),
    updatedAt: Value(updatedAt),
  ),
);

Future<void> _seedBaseline(FushiDatabase db, String bookKey, int norm) =>
    db.setSyncBaseline(
      bookKey,
      kInterconnectBookProgressDimension,
      BookProgressBaseline(sectionIndex: 0, normCharOffset: norm).encode(),
    );

RemoteBookProgress _host(int norm, int updatedAt) => RemoteBookProgress(
  sectionIndex: 0,
  normCharOffset: norm,
  charOffset: -1,
  updatedAtMs: updatedAt,
);

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    // 「应用」会跑一轮互联聚合同步；testWidgets 的 FakeAsync 里推不动后台所有者上百
    // 次跨 isolate 往返，这里让命令就地执行（执行位置另由
    // aggregate_sync_off_ui_isolate_test.dart 用真后台所有者钉住）。
    debugAggregateSyncOwnerInline = true;
  });
  tearDown(() => debugAggregateSyncOwnerInline = false);

  Future<void> pumpDialog(
    WidgetTester tester,
    FushiDatabase db,
    _FakeInterconnectBackend fake, {
    bool conflictsOnly = false,
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: SyncCompareDialog(
              db: db,
              backend: fake,
              conflictsOnly: conflictsOnly,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('both sides moved off the position baseline -> conflict row '
      'with host DB progress in the remote column', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await _seedBaseline(db, 'BookA', 1000);
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    await pumpDialog(tester, db, fake, conflictsOnly: true);

    expect(find.text(t.sync_compare_conflicts), findsOneWidget);
    expect(find.text('BookA'), findsOneWidget);
    // 远端列是 host DB 的 90.0%，不是文件箱（这里根本没有文件箱数据）。
    expect(find.text('90.0%'), findsOneWidget);
    expect(find.text('30.0%'), findsOneWidget);
  });

  testWidgets('host merely reopened (position on baseline) while local read '
      'on -> not a conflict', (WidgetTester tester) async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 5000, updatedAt: 2000);
    await _seedBaseline(db, 'BookA', 1000);
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(1000, 9000)},
    );
    await pumpDialog(tester, db, fake, conflictsOnly: true);

    // conflictsOnly 模式下没有冲突 → 空态，而不是把「host 时间戳更新」当分叉。
    expect(find.text(t.sync_compare_conflicts), findsNothing);
    expect(find.text('BookA'), findsNothing);
  });

  testWidgets('no baseline yet and both differ -> conflict (no silent LWW)', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    await pumpDialog(tester, db, fake, conflictsOnly: true);
    expect(find.text(t.sync_compare_conflicts), findsOneWidget);
  });

  testWidgets('Apply "use local" pushes local progress to host DB with a '
      'strictly newer timestamp and records the baseline', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await _seedBaseline(db, 'BookA', 1000);
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    await pumpDialog(tester, db, fake, conflictsOnly: true);
    expect(find.text(t.sync_compare_conflicts), findsOneWidget);

    // 英文下 sync_compare_local（列头）与 sync_compare_use_local（分段按钮）同为
    // "Local"：列头在前、分段按钮在后，取 last 才是可点的那个。
    await tester.tap(find.text(t.sync_compare_use_local).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.sync_compare_apply(count: 1)));
    await tester.pumpAndSettle();

    final RemoteBookProgress? pushed = fake.putProgress['BookA'];
    expect(pushed, isNotNull, reason: '选本机必须经 live 端点推给 host');
    expect(pushed!.normCharOffset, 3000);
    expect(
      pushed.updatedAtMs,
      greaterThan(5000),
      reason: 'host 端仍取较新，时间戳不严格新于 host 会被静默丢弃',
    );
    expect(
      fake.hostProgress['BookA']!.normCharOffset,
      3000,
      reason: 'host DB 真的换成了本机位置',
    );
    // 本机行与 host 对齐到同一时刻，基线推进到本机位置。
    final ReaderPositionRow? local = await db.getReaderPosition(book.uid);
    expect(local!.normCharOffset, 3000);
    expect(local.updatedAt, pushed.updatedAtMs);
    expect(
      BookProgressBaseline.decode(
        await db.getSyncBaseline('BookA', kInterconnectBookProgressDimension),
      ),
      isA<BookProgressBaseline>().having((b) => b.normCharOffset, 'norm', 3000),
    );
  });

  testWidgets(
    'live GET failing at load: no file-box fallback, Apply "use local" still '
    'pushes to host DB and never writes the file box',
    (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _seedBook(db, 'BookA');
      await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
      final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
        hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
      );
      // 加载期那一次 live GET 失败 → 这一行没有 liveAction，远端显示无数据。
      fake.failRemoteProgressReads = 1;
      await pumpDialog(tester, db, fake);
      expect(find.text('BookA'), findsOneWidget);

      await tester.tap(find.text(t.sync_compare_apply(count: 1)));
      await tester.pumpAndSettle();

      // 只要 host 有这本书就推（门槛是 remoteLiveTitle，不是加载期 GET 成功）。
      final RemoteBookProgress? pushed = fake.putProgress['BookA'];
      expect(pushed, isNotNull, reason: '选本机必须推到 host DB');
      expect(pushed!.normCharOffset, 3000);
      expect(fake.hostProgress['BookA']!.normCharOffset, 3000);
    },
  );

  test('互联对比：统计数与有声书断点取 host 真相，不读文件箱（反馈 kM-Gb_Xnu-）', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    await _seedBook(db, 'BookA');
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    fake.hostAggregate = const AggregateSnapshot(
      readingStats: <ReadingStatRecord>[
        ReadingStatRecord(
          title: 'BookA',
          dateKey: '2026-11-01',
          charactersRead: 10,
          readingTimeMs: 1,
          lastStatisticModified: 1,
        ),
        ReadingStatRecord(
          title: 'BookA',
          dateKey: '2026-11-02',
          charactersRead: 10,
          readingTimeMs: 1,
          lastStatisticModified: 1,
        ),
        ReadingStatRecord(
          title: 'Other',
          dateKey: '2026-11-02',
          charactersRead: 10,
          readingTimeMs: 1,
          lastStatisticModified: 1,
        ),
      ],
    );
    fake.hostAudiobooks.add(
      const RemoteAudiobookInfo(
        bookKey: 'BookA',
        title: 'BookA',
        positionMs: 12500,
        positionUpdatedAtMs: 777,
      ),
    );

    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      fake,
    );
    expect(entries.map((SyncCompareEntry e) => e.title), <String>['BookA']);
    final SyncCompareEntry row = entries.single;
    expect(row.remoteStatsCount, 2, reason: 'host reading_statistics 里这本书的行数');
    expect(row.remoteAudioPosSec, 12.5);
    expect(row.remoteLiveAudiobookKey, 'BookA');
    expect(row.remoteFolderId, isNull);
  });

  test('互联「应用」：有声书断点按选择经 live 端点落地，统计与 host 合并', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await becomeInterconnectClient(SyncRepository(db));
    await SyncRepository(db).setInterconnectSyncStatsEnabled(true);
    await db.seedAudiobookPosition('BookA', 4000);
    await db.seedAudiobookPositionStamp('BookA', 2000);
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(3000, 1000)},
    );
    fake.hostAggregate = const AggregateSnapshot();
    fake.hostAudiobooks.add(
      const RemoteAudiobookInfo(bookKey: 'BookA', title: 'BookA'),
    );
    fake.hostAudioPositions['BookA'] = (positionMs: 9000, updatedAtMs: 5000);

    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      fake,
    );
    final SyncCompareEntry row = entries.single;
    expect(row.remoteAudioPosSec, 9, reason: '老 host 清单不内联断点时逐本 GET');

    // 选「用远端」：host 断点落回本机。
    final Directory tmp = Directory.systemTemp.createTempSync('cmp_live_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final int getsBeforeApply = fake.aggregateGets;
    SyncCompareApplyResult result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useRemote},
      tempDir: tmp,
    );
    expect(result.errors, isEmpty);
    expect(await db.audiobookPositionOr('BookA', 0), 9000);
    // 两端都没有统计：合并结果为空不 PUT（syncOverClient 的空合并短路），但必须向
    // host 取过一次聚合做并集。
    expect(fake.aggregateGets, getsBeforeApply + 1, reason: '统计按并集与 host 合并一次');
    expect(fake.aggregatePuts, 0);

    // 本机又听到 15000，选「用本地」：推给 host。
    await db.seedAudiobookPosition('BookA', 15000);
    await db.seedAudiobookPositionStamp('BookA', 9000);
    result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useLocal},
      tempDir: tmp,
    );
    expect(result.errors, isEmpty);
    expect(fake.putAudioPositions['BookA']?.positionMs, 15000);
  });

  // host 上聚合 GET 与 PUT 是同一个处理器：GET 说端点不存在时不 PUT，统计这一项记成
  // 「对端版本过旧」（与同步编排同一条提示），而不是一句通用的「统计失败」。
  test('互联「应用」：host 没有聚合端点 → 不 PUT，统计记对端版本过旧', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await becomeInterconnectClient(SyncRepository(db));
    await SyncRepository(db).setInterconnectSyncStatsEnabled(true);
    await db.setMiningCount(
      sourceType: 'book',
      dateKey: '2026-06-01',
      count: 3,
    );
    await AudiobookStateStore(
      db,
    ).putPosition('BookA', positionMs: 4000, stampMs: 2000);
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(3000, 1000)},
    );
    fake.hostAggregate = null;
    fake.hostAudiobooks.add(
      const RemoteAudiobookInfo(bookKey: 'BookA', title: 'BookA'),
    );
    fake.hostAudioPositions['BookA'] = (positionMs: 9000, updatedAtMs: 5000);

    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      fake,
    );
    final Directory tmp = Directory.systemTemp.createTempSync('cmp_live_old_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final SyncCompareApplyResult result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useRemote},
      tempDir: tmp,
    );
    expect(fake.aggregatePuts, 0, reason: '端点不存在时一次 PUT 都不发');
    expect(result.errors, <String>[t.sync_statistics]);
    expect(
      result.failureReasons[t.sync_statistics],
      syncPeerGapLine(
        const SyncPeerGap(
          dimension: SyncPeerGapDimension.aggregate,
          outdated: true,
        ),
      ),
    );
  });

  // BUG-5359：章节式互联漫画没有书级进度（加载期已不做 live 探测），但条目仍带
  // remoteLiveTitle；「应用」此前照样走书级进度 → `_hostKey` 抛 ArgumentError，这本书
  // 记失败，后面的有声书断点同步也被短路。
  test('章节式互联漫画：对比不判书级方向，「应用」不碰书级端点，有声书照常', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    const String peerKey = 'peer-chaptered';
    final String localKey = InterconnectMangaCatalog.localBookKeyFor(peerKey);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: localKey,
        title: 'BookA',
        epubPath: '',
        extractDir: null,
        chapterCount: 0,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
        sourceMetadata: Value<String?>(
          InterconnectMangaCatalog.entryFor(
            const RemoteBookInfo(
              title: 'BookA',
              hasContent: false,
              bookKey: peerKey,
              format: 'manga',
              hasMangaChapters: true,
            ),
          ).encode(),
        ),
      ),
    );
    final EpubBookRow book = (await db.getEpubBook(localKey))!;
    expect(book.progressShape.hasBookLevel, isFalse);
    // 本机在某一话读到第 6 页：章节式没有书级进度，这只是章状态。
    await db.saveMangaChapterState(
      bookUid: book.uid,
      chapterKey: 'ch-1',
      lastPage: 5,
    );
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(0, 1000)},
    );
    fake.hostAggregate = const AggregateSnapshot();
    fake.hostAudiobooks.add(
      RemoteAudiobookInfo(bookKey: localKey, title: 'BookA'),
    );
    fake.hostAudioPositions[localKey] = (positionMs: 9000, updatedAtMs: 5000);

    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      fake,
    );
    final SyncCompareEntry row = entries.single;
    expect(row.remoteLiveTitle, 'BookA');
    expect(row.syncsBookProgress, isFalse);
    expect(row.hasConflict, isFalse);
    expect(row.autoDirection, SyncDirection.synced);
    expect(defaultSyncCompareChoices(entries)['BookA'], SyncChoice.skip);
    expect(fake.bookProgressReads, 0);

    final Directory tmp = Directory.systemTemp.createTempSync('cmp_live_ch_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    // 用户显式点了「用远端」：书级零调用，有声书按它自己的三方结论落回本机。
    SyncCompareApplyResult result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useRemote},
      tempDir: tmp,
    );
    expect(result.errors, isEmpty, reason: result.describeFailures());
    expect(fake.bookProgressReads, 0);
    expect(fake.putProgress, isEmpty);
    expect(await db.audiobookPositionOr(localKey, 0), 9000);

    // 「全部用本地」：同样不碰书级端点，有声书断点推给 host。
    await db.seedAudiobookPosition(localKey, 15000);
    await db.seedAudiobookPositionStamp(localKey, 9000);
    result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useLocal},
      tempDir: tmp,
    );
    expect(result.errors, isEmpty, reason: result.describeFailures());
    expect(fake.bookProgressReads, 0);
    expect(fake.putProgress, isEmpty);
    expect(fake.putAudioPositions[localKey]?.positionMs, 15000);
    expect(
      (await db.getMangaChapterState(
        bookUid: book.uid,
        chapterKey: 'ch-1',
      ))!.lastPage,
      5,
      reason: '章内页码不被书级同步改写',
    );
    expect(await db.getBookPosition(book.uid), isNull);
  });

  testWidgets('Apply "use remote" lands host DB progress locally and records '
      'the baseline', (WidgetTester tester) async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await _seedBaseline(db, 'BookA', 1000);
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    await pumpDialog(tester, db, fake, conflictsOnly: true);
    expect(find.text(t.sync_compare_conflicts), findsOneWidget);

    await tester.tap(find.text(t.sync_compare_use_remote).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.sync_compare_apply(count: 1)));
    await tester.pumpAndSettle();

    final ReaderPositionRow? local = await db.getReaderPosition(book.uid);
    expect(local!.normCharOffset, 9000, reason: '选远端 → host 位置落回本机');
    expect(local.updatedAt, 5000);
    expect(fake.putProgress, isEmpty, reason: '选远端不该往 host 推任何东西');
    expect(
      BookProgressBaseline.decode(
        await db.getSyncBaseline('BookA', kInterconnectBookProgressDimension),
      ),
      isA<BookProgressBaseline>().having((b) => b.normCharOffset, 'norm', 9000),
    );
  });

  // BUG-4433：对比弹窗里书进度冲突选「本地」，以前把这个选择原样套到有声书断点上
  // （直接 pushLocal，不走有声书自己的三方判定）。有声书只有 host 动过时，host 上
  // 更新的断点会被本机旧值推回去。
  test('对比「应用」：书冲突选本地，有声书只 host 动过 → 按三方结论落 host 值', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await _seedBaseline(db, 'BookA', 1000);
    // 有声书：基线 = 本端 4000；host 前进到 8000。
    await db.seedAudiobookPosition('BookA', 4000);
    await db.seedAudiobookPositionStamp('BookA', 2000);
    await db.setSyncBaseline(
      'BookA',
      kInterconnectAudiobookPositionDimension,
      4000,
    );
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    // 现版本 host：有聚合端点（「应用」会与它合并统计）。
    fake.hostAggregate = const AggregateSnapshot();
    fake.hostAudiobooks.add(
      const RemoteAudiobookInfo(
        bookKey: 'BookA',
        title: 'BookA',
        positionMs: 8000,
        positionUpdatedAtMs: 6000,
      ),
    );
    fake.hostAudioPositions['BookA'] = (positionMs: 8000, updatedAtMs: 6000);

    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      fake,
    );
    final SyncCompareEntry row = entries.single;
    expect(row.hasConflict, isTrue, reason: '书进度两端都偏离基线');
    expect(row.liveRemoteAudio, (positionMs: 8000, updatedAtMs: 6000));
    expect(row.liveLocalAudio, (positionMs: 4000, updatedAtMs: 2000));

    final Directory tmp = Directory.systemTemp.createTempSync('cmp_audio_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final SyncCompareApplyResult result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useLocal},
      tempDir: tmp,
    );
    expect(result.errors, isEmpty);
    expect(fake.putProgress['BookA']?.normCharOffset, 3000, reason: '书按选择推本地');
    expect(
      fake.putAudioPositions,
      isEmpty,
      reason: '有声书只 host 动过：不得把本机旧断点推回 host',
    );
    expect(fake.hostAudioPositions['BookA']?.positionMs, 8000);
    expect(
      await db.audiobookPositionOr('BookA', 0),
      8000,
      reason: '按三方结论把 host 断点落回本机',
    );
    expect(
      await db.getSyncBaseline(
        'BookA',
        kInterconnectAudiobookPositionDimension,
      ),
      8000,
    );
  });

  test('对比「应用」：书与有声书都分叉、加载后 host 有声书又变 → 有声书两端不动', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await _seedBaseline(db, 'BookA', 1000);
    // 有声书：基线 4000，本端 5000，host 7000 —— 真分叉。
    await db.seedAudiobookPosition('BookA', 5000);
    await db.seedAudiobookPositionStamp('BookA', 2000);
    await db.setSyncBaseline(
      'BookA',
      kInterconnectAudiobookPositionDimension,
      4000,
    );
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    // 现版本 host：有聚合端点（「应用」会与它合并统计）。
    fake.hostAggregate = const AggregateSnapshot();
    fake.hostAudiobooks.add(
      const RemoteAudiobookInfo(
        bookKey: 'BookA',
        title: 'BookA',
        positionMs: 7000,
        positionUpdatedAtMs: 3000,
      ),
    );
    fake.hostAudioPositions['BookA'] = (positionMs: 7000, updatedAtMs: 3000);

    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      fake,
    );
    expect(entries.single.liveRemoteAudio, (
      positionMs: 7000,
      updatedAtMs: 3000,
    ));
    // 用户看着这一行时，第三台设备把 host 有声书推到 7500。
    fake.hostAudioPositions['BookA'] = (positionMs: 7500, updatedAtMs: 4000);

    final Directory tmp = Directory.systemTemp.createTempSync('cmp_audio_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final SyncCompareApplyResult result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useLocal},
      tempDir: tmp,
    );
    expect(result.errors, isEmpty);
    expect(fake.putAudioPositions, isEmpty, reason: '用户没见过 7500，不覆盖');
    expect(fake.hostAudioPositions['BookA']?.positionMs, 7500);
    expect(await db.audiobookPositionOr('BookA', 0), 5000);
    expect(
      await db.getSyncBaseline(
        'BookA',
        kInterconnectAudiobookPositionDimension,
      ),
      4000,
      reason: '基线不被改写，冲突不被吞',
    );
    final List<PlaybackPositionConflictView> views =
        await loadPlaybackPositionConflicts(
          db: db,
          backend: fake,
          conflicts: <SyncConflict>[
            SyncConflict(
              assetKey: 'BookA',
              dimension: kInterconnectAudiobookPositionDimension,
              title: 'BookA',
              localVersion: 2000,
              remoteVersion: 4000,
            ),
          ],
        );
    expect(views, hasLength(1), reason: '有声书分叉仍交给播放位置冲突弹窗');
  });

  test('对比「应用」：书与有声书都分叉、host 仍是看到的值 → 按这一行的选择落地', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _seedBook(db, 'BookA');
    await _seedPosition(db, book.uid, norm: 3000, updatedAt: 1000);
    await _seedBaseline(db, 'BookA', 1000);
    await db.seedAudiobookPosition('BookA', 5000);
    await db.seedAudiobookPositionStamp('BookA', 2000);
    await db.setSyncBaseline(
      'BookA',
      kInterconnectAudiobookPositionDimension,
      4000,
    );
    final _FakeInterconnectBackend fake = _FakeInterconnectBackend(
      hostProgress: <String, RemoteBookProgress>{'BookA': _host(9000, 5000)},
    );
    // 现版本 host：有聚合端点（「应用」会与它合并统计）。
    fake.hostAggregate = const AggregateSnapshot();
    fake.hostAudiobooks.add(
      const RemoteAudiobookInfo(
        bookKey: 'BookA',
        title: 'BookA',
        positionMs: 7000,
        positionUpdatedAtMs: 3000,
      ),
    );
    fake.hostAudioPositions['BookA'] = (positionMs: 7000, updatedAtMs: 3000);

    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      fake,
    );
    final Directory tmp = Directory.systemTemp.createTempSync('cmp_audio_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final SyncCompareApplyResult result = await applySyncCompareChoices(
      db: db,
      backend: fake,
      actionable: entries,
      choices: <String, SyncChoice>{'BookA': SyncChoice.useLocal},
      tempDir: tmp,
    );
    expect(result.errors, isEmpty);
    expect(fake.hostAudioPositions['BookA']?.positionMs, 5000);
    expect(
      await db.getSyncBaseline(
        'BookA',
        kInterconnectAudiobookPositionDimension,
      ),
      5000,
    );
  });
}
