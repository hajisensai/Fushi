import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi/src/sync/remote_audiobook_revision_store.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/audiobook_content_revision.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;

import '../helpers/item_menu.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/real_until.dart';
import '../helpers/book_stream_overrides.dart';

/// 互联有声书「对端有更新」：本机整包下载时记下**包 manifest** 里的
/// `contentRevision`，之后 host 清单里的值不同（host 上换过音频 / 字幕）→ 书卡副行
/// 提示「对端有更新」，菜单里「重新下载」改叫「下载更新」排第一；点它整本重新拉取
/// （`fresh`），落地后记下新版本、提示消失。只更新字幕不动记录，提示留着。
const String _uid = 'srt-solo';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('fushi_ab_update_pp');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => temp.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  late FushiDatabase db;
  late FushiDatabase hostDb;
  late AppModel appModel;
  late PreferencesRepository prefs;
  late ProviderContainer container;
  late SrtBook localBook;
  // host 那本此刻的真实内容版本（包 manifest 里会写的值）。
  late String hostRevision;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    hostDb = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_ab_update_store',
    );
    appModel = _AppModel(storeDir)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
    appModel.populateMediaTypes();
    appModel.populateMediaSources();

    // 本机：之前从对端下载的纯字幕书（音频在盘上，不是断链态）。
    final Directory local = Directory(p.join(temp.path, 'local'))
      ..createSync(recursive: true);
    final File localAudio = File(p.join(local.path, 'solo01.mp3'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final File localSrt = File(p.join(local.path, 'solo.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\n一行目\n');
    await db.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: _uid,
        title: 'Solo Cast',
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(<String>[localAudio.path]),
        ),
        srtPath: rootRegistry.toStored(localSrt.path),
        importedAt: 1,
      ),
    );
    localBook = (await SrtBookRepository(db).findByUid(_uid))!;

    // host：同一本书，字幕换成了新版（下载更新后本机应拿到它）。
    final Directory host = Directory(p.join(temp.path, 'host'))
      ..createSync(recursive: true);
    final File hostAudio = File(p.join(host.path, 'solo01.mp3'))
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
    final File hostSrt = File(p.join(host.path, 'solo.srt'))
      ..writeAsStringSync(
        '1\n00:00:00,000 --> 00:00:01,000\n一行目。\n\n'
        '2\n00:00:01,000 --> 00:00:02,000\n二行目。\n',
      );
    await hostDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: _uid,
        title: 'Solo Cast',
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(<String>[hostAudio.path]),
        ),
        srtPath: rootRegistry.toStored(hostSrt.path),
        importedAt: 1,
      ),
    );
    await hostDb.replaceCuesForBook(_uid, <AudioCuesCompanion>[
      for (final (int i, String text) in <(int, String)>[
        (0, '一行目。'),
        (1, '二行目。'),
      ])
        AudioCuesCompanion.insert(
          bookKey: _uid,
          chapterHref: SrtParser.defaultChapter,
          sentenceIndex: i,
          textFragmentId: 'f$i',
          cueText: text,
          startMs: i * 1000,
          endMs: (i + 1) * 1000,
          audioFileIndex: 0,
        ),
    ]);
    hostRevision = (await audiobookContentState(
      hostDb,
      audiobook: null,
      srtBook: (await hostDb.getSrtBookByUid(_uid))!,
    )).revision;

    container = ProviderContainer(
      overrides: <Override>[
        appProvider.overrideWith((ref) => appModel),
        completedEpubBookKeysOneShotOverride(),
        fushiBooksProvider.overrideWith(
          (ref, language) => Future<List<MediaItem>>.value(const <MediaItem>[]),
        ),
        srtBooksProvider.overrideWith(
          (ref) => Future<List<SrtBook>>.value(<SrtBook>[localBook]),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    await hostDb.close();
  });

  Widget host(Widget body) => UncontrolledProviderScope(
    container: container,
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: gridShellTheme(),
          builder: (BuildContext context, Widget? child) =>
              child ?? const SizedBox.shrink(),
          home: Scaffold(body: body),
        ),
      ),
    ),
  );

  ReaderFushiHistoryPage buildPage(RemoteBookClient client) =>
      ReaderFushiHistoryPage(
        remoteBookSourcesLoader: () async => <RemoteBookClient>[client],
        remoteBookDownloadDestination: (RemoteBookInfo book) async =>
            File(p.join(temp.path, '${book.title.hashCode}.epub')),
        remoteBookImporter: (File file) async => null,
      );

  Future<void> seedRecord(String revision) =>
      // 测试 client 没有配对地址：对端身份为空，按不分 host 的来源记。
      RemoteAudiobookRevisionStore(db).recordUnhostedRevision(
        key: remoteAudiobookRevisionKeyForSrt(_uid),
        librarySourceId: 'interconnect',
        revision: revision,
      );

  final Finder updateMeta = find.byKey(
    const ValueKey<String>('shelf_meta_audiobook_update'),
  );

  Future<String?> storedRevision(WidgetTester tester) async =>
      (await tester.runAsync(
        () => RemoteAudiobookRevisionStore(db).load(),
      ))!.of(remoteAudiobookRevisionKeyForSrt(_uid), 'interconnect|')?.revision;

  /// 长按书卡 → 点菜单项 [label] → 等下载任务结束。
  Future<void> runMenuDownload(WidgetTester tester, String label) async {
    await tester.longPress(
      find.byKey(const ValueKey<String>('srt_entry_$_uid')),
    );
    await tester.pumpAndSettle();
    final InterconnectDownloadManager manager = container.read(
      interconnectDownloadManagerProvider,
    );
    final String taskId = InterconnectDownloadManager.srtAudiobookTaskId(_uid);
    // 菜单动作多于一屏时（整理组多了「NSFW」一项后，内容组的「从对端更新字幕」
    // 落到 800×600 测试视口之外）先滚到可见再点，否则 tap 打空、什么都不触发。
    expect(await revealItemMenuAction(tester, label), isTrue);
    await tester.ensureVisible(find.text(label));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text(label));
      await untilReal(
        () {
          final InterconnectDownloadStatus? status = manager
              .taskFor(taskId)
              ?.status;
          return status == InterconnectDownloadStatus.completed ||
              status == InterconnectDownloadStatus.failed;
        },
        what: 'download task $taskId reached completed / failed',
        interval: const Duration(milliseconds: 20),
      );
    });
    await tester.pumpAndSettle();
    expect(manager.taskFor(taskId)?.error, isNull);
  }

  testWidgets('host 版本与下载时相同：不提示更新', (WidgetTester tester) async {
    await seedRecord('r2-same');
    final _FakeHost client = _FakeHost(hostDb, revision: 'r2-same');

    await tester.pumpWidget(host(buildPage(client)));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('srt_entry_$_uid')),
      findsOneWidget,
    );
    expect(updateMeta, findsNothing);
  });

  testWidgets('字幕没能分到各音频文件（拍板台 pr4882b）：副行换警示并悬停给出文件，优先于「对端有更新」', (
    WidgetTester tester,
  ) async {
    await seedRecord('r2-old');
    localBook.cuesNotSplitFiles = <String>['solo02.mp3'];
    final _FakeHost client = _FakeHost(hostDb, revision: 'r2-new');

    await tester.pumpWidget(host(buildPage(client)));
    await tester.pumpAndSettle();

    final Finder unsplit = find.byKey(
      const ValueKey<String>('shelf_meta_srt_cues_not_split'),
    );
    expect(unsplit, findsOneWidget);
    expect(
      find.descendant(
        of: unsplit,
        matching: find.textContaining(t.shelf_card_meta_cues_not_split),
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is FushiTooltip &&
            w.message == t.audiobook_cue_split_failed(files: 'solo02.mp3'),
      ),
      findsOneWidget,
    );
    expect(updateMeta, findsNothing);
  });

  testWidgets('host 版本变了：副行提示「对端有更新」，菜单「下载更新」整本重拉并记下新版本', (
    WidgetTester tester,
  ) async {
    await seedRecord('r2-old');
    final _FakeHost client = _FakeHost(hostDb, revision: hostRevision);

    await tester.pumpWidget(host(buildPage(client)));
    await tester.pumpAndSettle();

    expect(updateMeta, findsOneWidget);
    expect(
      find.textContaining(t.remote_book_audiobook_update_available),
      findsOneWidget,
    );

    await tester.longPress(
      find.byKey(const ValueKey<String>('srt_entry_$_uid')),
    );
    await tester.pumpAndSettle();
    final Finder download = find.text(t.remote_book_audiobook_update_download);
    expect(download, findsOneWidget);
    expect(
      await revealItemMenuAction(tester, t.remote_book_audiobook_redownload),
      isFalse,
      reason: '有更新时同一项改叫「下载更新」，不并列两个整本下载',
    );

    final InterconnectDownloadManager manager = container.read(
      interconnectDownloadManagerProvider,
    );
    final String taskId = InterconnectDownloadManager.srtAudiobookTaskId(_uid);
    // PR #3515 后动作面板顶上多了封面头，800×600 下面板内容超出它自己的滚动
    // 视口，「下载更新」落在视口下沿之外（tap 命中到遮罩）：先滚进视口再点。
    await tester.ensureVisible(download);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(download);
      await untilReal(
        () {
          final InterconnectDownloadStatus? status = manager
              .taskFor(taskId)
              ?.status;
          return status == InterconnectDownloadStatus.completed ||
              status == InterconnectDownloadStatus.failed;
        },
        what: 'download task $taskId reached completed / failed',
        interval: const Duration(milliseconds: 20),
      );
    });
    await tester.pumpAndSettle();

    expect(manager.taskFor(taskId)?.error, isNull);
    expect(client.fetches, <bool>[true], reason: '下载更新 = 整本重拉（fresh）');
    final List<AudioCueRow> cues = await db.getCuesForBook(_uid);
    expect(cues.map((AudioCueRow r) => r.cueText), <String>[
      '一行目。',
      '二行目。',
    ], reason: '本机拿到 host 的新字幕');
    expect(await storedRevision(tester), hostRevision);
    // 落地后书架重算远端状态（真 IO：读库 / 偏好），在 runAsync 里让它跑完再看。
    await pumpRealUntil(
      tester,
      () => updateMeta.evaluate().isEmpty,
      what: 'updateMeta.evaluate().isEmpty',
    );
    expect(updateMeta, findsNothing, reason: '落地后提示消失');
  });

  testWidgets('只更新字幕：不动下载记录，「对端有更新」留着直到整包下载', (WidgetTester tester) async {
    await seedRecord('r2-old');
    final _FakeHost client = _FakeHost(hostDb, revision: hostRevision);

    await tester.pumpWidget(host(buildPage(client)));
    await tester.pumpAndSettle();
    expect(updateMeta, findsOneWidget);

    await runMenuDownload(tester, t.remote_book_subtitles_refresh);

    expect(client.subtitleFetches, 1);
    expect(client.fetches, isEmpty, reason: '只拉了字幕侧包');
    final List<AudioCueRow> cues =
        await tester.runAsync(() => db.getCuesForBook(_uid))
            as List<AudioCueRow>;
    expect(cues.map((AudioCueRow r) => r.cueText), <String>[
      '一行目。',
      '二行目。',
    ], reason: '字幕确实换成了 host 的新版');
    expect(
      await storedRevision(tester),
      'r2-old',
      reason: '字幕刷新没换音频：记 host 当前版本会把 host 换音频藏起来',
    );
    for (int i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(updateMeta, findsOneWidget, reason: '提示留着，直到整包下载更新');
  });

  testWidgets('host 认增量包：「下载更新」只取本机没有的，装完照样是新的一版', (WidgetTester tester) async {
    await seedRecord('r2-old');
    final _FakeHost client = _FakeHost(
      hostDb,
      revision: hostRevision,
      partial: true,
    );
    await tester.pumpWidget(host(buildPage(client)));
    await tester.pumpAndSettle();
    await runMenuDownload(tester, t.remote_book_audiobook_update_download);

    expect(client.partialFetches.single, isNotEmpty);
    expect(client.fetches, isEmpty, reason: '没有再下整包');
    final List<AudioCueRow> cues =
        await tester.runAsync(() => db.getCuesForBook(_uid))
            as List<AudioCueRow>;
    expect(cues.map((AudioCueRow r) => r.cueText), <String>['一行目。', '二行目。']);
    expect(await storedRevision(tester), hostRevision);
  });

  testWidgets('host 认增量包：「重新下载」仍整本重取（本机文件可能就是坏的）', (WidgetTester tester) async {
    await seedRecord('r2-same');
    final _FakeHost client = _FakeHost(
      hostDb,
      revision: 'r2-same',
      partial: true,
    );
    await tester.pumpWidget(host(buildPage(client)));
    await tester.pumpAndSettle();
    await runMenuDownload(tester, t.remote_book_audiobook_redownload);

    expect(client.partialFetches, isEmpty);
    expect(client.fetches, <bool>[true]);
  });

  testWidgets('记下的版本取自下载的包，不取（可能过期的）清单缓存', (WidgetTester tester) async {
    await seedRecord('r2-old');
    // 清单还是旧缓存（报的值既不是旧记录也不是包的真实版本）。
    final _FakeHost client = _FakeHost(hostDb, revision: 'r2-stale-list');

    await tester.pumpWidget(host(buildPage(client)));
    await tester.pumpAndSettle();
    await runMenuDownload(tester, t.remote_book_audiobook_update_download);

    expect(client.fetches, <bool>[true]);
    expect(await storedRevision(tester), hostRevision);
    expect(hostRevision, isNot('r2-stale-list'));
  });

  test('并发记两本（书架下载与同步 sweep 同时）：两条都在，不互相覆盖', () async {
    final FushiDatabase store = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    addTearDown(store.close);
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 8; i++)
        RemoteAudiobookRevisionStore(store).recordUnhostedRevision(
          key: 'book:k$i',
          librarySourceId: 'interconnect',
          revision: 'r1-a',
        ),
    ]);
    expect(
      (await RemoteAudiobookRevisionStore(store).load()).keys.toSet(),
      <String>{for (int i = 0; i < 8; i++) 'book:k$i'},
    );
  });

  test('判据：没记过 / 换了对端 / 旧 host 不报版本都不提示', () {
    const RemoteAudiobookRevisionRecord rec = RemoteAudiobookRevisionRecord(
      sourceId: 'interconnect|host-a',
      revision: 'r1-a',
    );
    expect(
      remoteAudiobookUpdateAvailable(
        stored: rec,
        sourceId: 'interconnect|host-a',
        remoteRevision: 'r1-b',
      ),
      isTrue,
    );
    expect(
      remoteAudiobookUpdateAvailable(
        stored: null,
        sourceId: 'interconnect|host-a',
        remoteRevision: 'r1-b',
      ),
      isFalse,
    );
    expect(
      remoteAudiobookUpdateAvailable(
        stored: rec,
        sourceId: 'interconnect|host-b',
        remoteRevision: 'r1-b',
      ),
      isFalse,
    );
    expect(
      remoteAudiobookUpdateAvailable(
        stored: rec,
        sourceId: 'interconnect|host-a',
        remoteRevision: null,
      ),
      isFalse,
    );
    final RemoteAudiobookRevisionTable decoded =
        RemoteAudiobookRevisionTable.decode(
          (RemoteAudiobookRevisionTable()..put('srt:x', rec)).encode(),
        );
    expect(decoded.of('srt:x', rec.sourceId)?.revision, 'r1-a');
    expect(RemoteAudiobookRevisionTable.decode('not json').keys, isEmpty);
    expect(
      remoteAudiobookUpdateKeys(
        bookRefetch: const <String, String>{'local-key': 'host-key'},
        srtRefetchUids: const <String>['u1', 'u2'],
        remoteRevisions: const <String, String>{
          'host-key': 'r1-b',
          'u1': 'r1-a',
          'u2': 'r1-z',
        },
        stored: const <String, RemoteAudiobookRevisionRecord>{
          'book:local-key': rec,
          'srt:u1': rec,
        },
        sourceId: 'interconnect|host-a',
      ),
      <String>{'book:local-key'},
    );
  });
}

/// 互联后端假实现：清单报 [revision]；下载时现场从 host 库导出一份真包。
class _FakeHost extends InterconnectSyncBackend {
  _FakeHost(this.hostDb, {required this.revision, this.partial = false})
    : super.withProbe((String url, String token) async => true);

  final FushiDatabase hostDb;
  String revision;
  final List<bool> fetches = <bool>[];
  int subtitleFetches = 0;

  /// host 认不认增量包；认的话记下每次报来的本机文件。
  final bool partial;
  final List<Set<AudiobookPackageFile>> partialFetches =
      <Set<AudiobookPackageFile>>[];

  @override
  Future<HostCapabilities> hostCapabilities() async => partial
      ? HostCapabilities.fromDecoded(<String, Object?>{
          kHostCapabilityGroup: <String, Object?>{
            kAudiobookPartialPackageCapability: true,
          },
        })
      : HostCapabilities.legacyHost;

  @override
  Future<bool> getRemoteAudiobookPartial(
    String identity,
    File dest, {
    required Iterable<AudiobookPackageFile> have,
    void Function(double progress)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    partialFetches.add(have.toSet());
    dest.parent.createSync(recursive: true);
    await SyncAssetPackageService(db: hostDb).exportAudioDatabasePackage(
      srtBookUid: identity,
      outputFile: dest,
      omit: have.toSet(),
    );
    return true;
  }

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async =>
      const <RemoteBookInfo>[];

  @override
  Future<List<RemoteAudiobookInfo>> listRemoteAudiobooks() async =>
      <RemoteAudiobookInfo>[
        RemoteAudiobookInfo(
          bookKey: '',
          uid: _uid,
          title: 'Solo Cast',
          contentRevision: revision,
        ),
      ];

  @override
  Future<void> getRemoteAudiobook(
    String bookKey,
    File dest, {
    void Function(double progress)? onProgress,
    bool fresh = false,
    Future<void>? cancelSignal,
  }) async {
    fetches.add(fresh);
    dest.parent.createSync(recursive: true);
    await SyncAssetPackageService(
      db: hostDb,
    ).exportAudioDatabasePackage(srtBookUid: bookKey, outputFile: dest);
  }

  @override
  Future<void> getRemoteAudiobookSubtitles(
    String identity,
    File dest, {
    void Function(double progress)? onProgress,
  }) async {
    subtitleFetches++;
    dest.parent.createSync(recursive: true);
    await SyncAssetPackageService(
      db: hostDb,
    ).exportAudioSubtitlePackage(srtBookUid: identity, outputFile: dest);
  }
}

/// 下载落地要 `appModel.appDirectory`（有声书根 `<app>/audiobooks`）。
class _AppModel extends AppModel {
  _AppModel(this._dir) : super(testPlatformServices());

  final Directory _dir;

  @override
  Directory get appDirectory => _dir;
}
