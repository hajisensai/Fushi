import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart'
    show AutoFrameCoverReleaseResult;
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/metadata/book_art_store.dart';
import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

import '../helpers/storage_test_owners.dart';

/// 封面类目按来源放开逐条删除（拍板台 design-arch-b1-cover-anime4k）：可删性只由来源
/// 推出——自动生成的可删、删除交给岛的原语（同一事务清引用）；用户定的、来源没记录的
/// 只读；没有岛认领的封面区域照旧按区域登记只读（BUG-5613）。
List<int> _png(int width, int height) =>
    img.encodePng(img.Image(width: width, height: height));

void main() {
  // 删除原语会驱逐解码缓存（ImageCache 要 binding）。
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late Directory docs;
  late Directory support;
  late Directory cache;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('cover_owner_test');
    docs = Directory(p.join(tempRoot.path, 'docs'))..createSync();
    support = Directory(p.join(tempRoot.path, 'support'))..createSync();
    cache = Directory(p.join(tempRoot.path, 'cache'))..createSync();
  });

  tearDown(() {
    try {
      tempRoot.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  String writeFile(String path, int bytes) {
    final File f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(List<int>.filled(bytes, 0x61));
    return f.path;
  }

  StorageUsageService service() => StorageUsageService(
    documentsRoot: () async => docs,
    supportRoot: () async => support,
    cacheRoots: () async => <Directory>[cache],
    documentsRootIsFushiOwned: () async => true,
    isolateRunner: <R>(R Function() computation) async => computation(),
  );

  Future<StorageCategoryUsage> coversOf(
    StorageUsageService svc,
    StorageUsageActions actions,
  ) async => (await svc.report(
    owners: actions.owners,
    freshness: StorageUsageFreshness.rescan,
  )).category(StorageCategoryId.covers);

  StorageEntryUsage entryAt(StorageCategoryUsage usage, String path) =>
      usage.entries.singleWhere((StorageEntryUsage e) => p.equals(e.id, path));

  test('视频封面按来源记录判可删；音乐封面全是生成物；没有岛的区域只读', () async {
    final String auto = writeFile(
      p.join(docs.path, 'video_covers', 'a.jpg'),
      10,
    );
    final String manual = writeFile(
      p.join(docs.path, 'video_covers', 'm.jpg'),
      20,
    );
    final String legacy = writeFile(
      p.join(docs.path, 'video_covers', 'l.jpg'),
      30,
    );
    // 两行指着同一个文件、其中一行是手动的：整条只读。
    final String shared = writeFile(
      p.join(docs.path, 'video_covers', 's.jpg'),
      40,
    );
    final String metaFile = writeFile(
      p.join(docs.path, 'video_covers', 'cover_meta.json'),
      5,
    );
    final String album = writeFile(
      p.join(docs.path, 'music_covers', 'rel-1.jpg'),
      50,
    );
    final String orphan = writeFile(
      p.join(docs.path, 'music_covers', 'remote-cache.jpg'),
      60,
    );
    final String game = writeFile(
      p.join(docs.path, 'game_covers', '7.png'),
      70,
    );

    final List<(String, String)> videoReleases = <(String, String)>[];
    final List<String> musicReleases = <String>[];
    final StorageUsageActions actions = fakeStorageActions(
      coverOwners: <CoverStorageOwner>[
        VideoCoverStorageOwner(
          rows: () async => <StorageVideoCoverRow>[
            (bookUid: 'a', title: 'Auto', coverPath: auto),
            (bookUid: 'm', title: 'Manual', coverPath: manual),
            (bookUid: 'l', title: 'Legacy', coverPath: legacy),
            (bookUid: 's1', title: 'S1', coverPath: shared),
            (bookUid: 's2', title: 'S2', coverPath: shared),
            // 悬空指针：文件不在盘上，不成明细。
            (
              bookUid: 'gone',
              title: 'Gone',
              coverPath: p.join(docs.path, 'video_covers', 'gone.jpg'),
            ),
          ],
          coverMeta: () async => <String, CoverMeta>{
            'a': const CoverMeta(origin: CoverOrigin.autoFrame),
            'm': const CoverMeta(origin: CoverOrigin.manual),
            's1': const CoverMeta(origin: CoverOrigin.autoFrame),
            's2': const CoverMeta(origin: CoverOrigin.sidecar),
            'gone': const CoverMeta(origin: CoverOrigin.autoFrame),
          },
          releaseCover: (String uid, String path) async {
            videoReleases.add((uid, path));
            return AutoFrameCoverReleaseResult.released;
          },
        ),
        MusicCoverStorageOwner(
          rows: () async => <StorageMusicCoverRow>[
            (albumUid: 'al', title: 'Album', coverPath: album),
          ],
          releaseCover: (String path) async {
            musicReleases.add(path);
            return null;
          },
        ),
      ],
    );
    final StorageUsageService svc = service();
    final StorageCategoryUsage covers = await coversOf(svc, actions);

    expect(entryAt(covers, auto).title, 'Auto');
    expect(entryAt(covers, auto).wireKind, VideoCoverStorageOwner.kWireKind);
    expect(entryAt(covers, auto).deletable, isTrue);
    expect(entryAt(covers, auto).bytes, 10);
    expect(entryAt(covers, manual).deletable, isFalse);
    expect(entryAt(covers, legacy).deletable, isFalse, reason: '来源没记录按用户资产');
    expect(entryAt(covers, shared).deletable, isFalse);
    expect(entryAt(covers, shared).title, 'S1 / S2');
    expect(
      covers.entries.where((StorageEntryUsage e) => e.title == 'Gone'),
      isEmpty,
    );
    // 来源账本不归岛：按区域登记只读。
    final StorageEntryUsage meta = covers.entries.singleWhere(
      (StorageEntryUsage e) => e.paths.contains(metaFile),
    );
    expect(meta.deletable, isFalse);
    expect(meta.wireKind, 'readOnly');

    expect(entryAt(covers, album).title, 'Album');
    expect(entryAt(covers, album).deletable, isTrue);
    expect(entryAt(covers, orphan).deletable, isTrue);
    expect(entryAt(covers, orphan).title, 'music_covers/remote-cache.jpg');

    final StorageEntryUsage gameRow = covers.entries.singleWhere(
      (StorageEntryUsage e) => e.paths.contains(game),
    );
    expect(gameRow.deletable, isFalse, reason: '没接岛的封面区域按区域登记只读');

    // 删除交给岛的原语：视频按每一行逐条释放，音乐整张释放。
    expect((await svc.deleteEntry(entryAt(covers, auto))).failure, isNull);
    expect(videoReleases, <(String, String)>[('a', auto)]);
    expect((await svc.deleteEntry(entryAt(covers, orphan))).failure, isNull);
    expect(musicReleases, <String>[orphan]);
    // 只读明细在执行端同样拒绝。
    await expectLater(
      svc.deleteEntry(entryAt(covers, manual)),
      throwsStateError,
    );
  });

  test('视频封面释放被拒时把原因带回给用户', () async {
    final String auto = writeFile(
      p.join(docs.path, 'video_covers', 'a.jpg'),
      10,
    );
    final StorageUsageActions actions = fakeStorageActions(
      coverOwners: <CoverStorageOwner>[
        VideoCoverStorageOwner(
          rows: () async => <StorageVideoCoverRow>[
            (bookUid: 'a', title: 'Auto', coverPath: auto),
          ],
          coverMeta: () async => <String, CoverMeta>{
            'a': const CoverMeta(origin: CoverOrigin.autoFrame),
          },
          // 列出之后用户换成了手动封面。
          releaseCover: (String _, String _) async =>
              AutoFrameCoverReleaseResult.notAutoFrame,
        ),
      ],
    );
    final StorageUsageService svc = service();
    final StorageCategoryUsage covers = await coversOf(svc, actions);

    final StorageEntryDeleteOutcome outcome = await svc.deleteEntry(
      entryAt(covers, auto),
    );
    expect(outcome.failure, 'Auto: ${t.storage_entry_cover_not_generated}');
    expect(outcome.changed, isFalse);
  });

  test('游戏封面按行上的来源判可删：自动获取 / 自动刮削可删，用户挑的与存量只读', () async {
    final String icon = writeFile(
      p.join(docs.path, 'game_covers', '1.png'),
      11,
    );
    final String auto = writeFile(
      p.join(docs.path, 'game_covers', '2.jpg'),
      12,
    );
    final String user = writeFile(
      p.join(docs.path, 'game_covers', '3.png'),
      13,
    );
    final String picked = writeFile(
      p.join(docs.path, 'game_covers', '4.jpg'),
      14,
    );
    final String legacy = writeFile(
      p.join(docs.path, 'game_covers', '5.png'),
      15,
    );
    // 没有行指着的残留：游戏封面区域不全是生成物，留给区域登记只读。
    final String stray = writeFile(
      p.join(docs.path, 'game_covers', 'stray.png'),
      16,
    );
    final List<(String, String)> releases = <(String, String)>[];
    final StorageUsageActions actions = fakeStorageActions(
      coverOwners: <CoverStorageOwner>[
        GameCoverStorageOwner(
          rows: () async => <StorageGameCoverRow>[
            (
              gameId: '1',
              title: 'Icon',
              coverPath: icon,
              origin: GalgameCoverOrigin.exeIcon,
            ),
            (
              gameId: '2',
              title: 'Auto',
              coverPath: auto,
              origin: GalgameCoverOrigin.scrapeAuto,
            ),
            (
              gameId: '3',
              title: 'User',
              coverPath: user,
              origin: GalgameCoverOrigin.userFile,
            ),
            (
              gameId: '4',
              title: 'Picked',
              coverPath: picked,
              origin: GalgameCoverOrigin.scrapePicked,
            ),
            (gameId: '5', title: 'Legacy', coverPath: legacy, origin: null),
          ],
          releaseCover: (String gameId, String path) async {
            releases.add((gameId, path));
            return null;
          },
        ),
      ],
    );
    final StorageUsageService svc = service();
    final StorageCategoryUsage covers = await coversOf(svc, actions);

    expect(entryAt(covers, icon).title, 'Icon');
    expect(entryAt(covers, icon).wireKind, GameCoverStorageOwner.kWireKind);
    expect(entryAt(covers, icon).deletable, isTrue);
    expect(entryAt(covers, auto).deletable, isTrue);
    expect(entryAt(covers, user).deletable, isFalse);
    expect(entryAt(covers, picked).deletable, isFalse);
    expect(entryAt(covers, legacy).deletable, isFalse, reason: '来源没记录按用户资产');
    final StorageEntryUsage strayRow = covers.entries.singleWhere(
      (StorageEntryUsage e) => e.paths.contains(stray),
    );
    expect(strayRow.deletable, isFalse);

    expect((await svc.deleteEntry(entryAt(covers, icon))).failure, isNull);
    expect(releases, <(String, String)>[('1', icon)]);
    await expectLater(svc.deleteEntry(entryAt(covers, user)), throwsStateError);
  });

  test('游戏封面的删除原语：库事务内重读指针与来源，成对清空；用户换过就不动', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final String cover = writeFile(
      p.join(docs.path, 'game_covers', 'g1.png'),
      10,
    );
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'g1',
        name: 'G1',
        exePath: null,
        workdir: null,
        addedAt: 1,
      ),
    );
    await db.setGalgameCover(
      'g1',
      path: rootRegistry.toStored(cover),
      origin: GalgameCoverOrigin.userFile,
    );
    int reloads = 0;
    Future<String?> release() => releaseGeneratedGameCoverFile(
      db,
      gameId: 'g1',
      coverPath: cover,
      onReleased: () async => reloads++,
    );

    // 列出时是生成物、删之前用户在同一路径换成了自己挑的图：不动。
    expect(await release(), t.storage_entry_cover_not_generated);
    expect((await db.getGalgame('g1'))!.coverPath, isNotNull);

    await db.setGalgameCover(
      'g1',
      path: rootRegistry.toStored(cover),
      origin: GalgameCoverOrigin.directoryImage,
    );
    expect(await release(), isNull);
    final GalgameRow row = (await db.getGalgame('g1'))!;
    expect(row.coverPath, isNull);
    expect(row.coverOrigin, isNull);
    expect(reloads, 1);

    // 指针已经不是这张了：不动。
    expect(await release(), t.storage_entry_cover_changed);
    expect(reloads, 1);
  });

  test('没有封面就不能有来源（指针与来源成对写）', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(
      () => db.setGalgameCover(
        'g1',
        path: null,
        origin: GalgameCoverOrigin.exeIcon,
      ),
      throwsArgumentError,
    );
  });

  test('书的刮削层逐书成明细：自动匹配的可删（连同来源记录），钉选的只读；override 缩略图不归它', () async {
    BookArtStore.resetForTesting();
    addTearDown(BookArtStore.resetForTesting);
    final Directory thumbs = Directory(p.join(docs.path, 'thumbnails'))
      ..createSync();
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final BookArtStore store = BookArtStore.of(thumbs, database: db);
    BookArtRecord record(String bookKey, {bool pinned = false}) =>
        BookArtRecord(
          bookKey: bookKey,
          source: 'mangabaka',
          seriesId: '42',
          seriesTitle: 'Series',
          volume: 3,
          bannerKey: 'mangabaka_42',
          scrapedAt: 1,
          pinned: pinned,
        );
    await store.write(record: record('auto'), coverBytes: _png(4, 6));
    await store.write(
      record: record('pinned', pinned: true),
      coverBytes: _png(6, 8),
    );
    final String override = writeFile(p.join(thumbs.path, 'override-hash'), 30);
    final String autoCover = store.coverPathFor('auto');
    final String pinnedCover = store.coverPathFor('pinned');
    final int autoBytes =
        File(autoCover).lengthSync() + File('$autoCover.json').lengthSync();

    final List<String> removed = <String>[];
    final StorageUsageActions actions = fakeStorageActions(
      coverOwners: <CoverStorageOwner>[
        BookArtStorageOwner(
          layers: store.layers,
          layerAt: store.layerAt,
          removeLayer: (String bookKey) async {
            removed.add(bookKey);
            await store.remove(bookKey);
          },
          titles: () async => <String, String>{'auto': 'Auto Book'},
        ),
      ],
    );
    final StorageUsageService svc = service();
    final StorageCategoryUsage covers = await coversOf(svc, actions);

    final StorageEntryUsage auto = entryAt(covers, autoCover);
    expect(auto.title, 'Auto Book');
    expect(auto.wireKind, BookArtStorageOwner.kWireKind);
    expect(auto.deletable, isTrue);
    expect(auto.bytes, autoBytes, reason: '卷封面连同来源记录');
    final StorageEntryUsage pinned = entryAt(covers, pinnedCover);
    expect(pinned.deletable, isFalse, reason: '钉选的系列是用户定的');
    expect(pinned.title, 'Series #3', reason: '库里没有这本书时用系列名与卷号');
    final StorageEntryUsage overrideRow = covers.entries.singleWhere(
      (StorageEntryUsage e) => e.paths.contains(override),
    );
    expect(overrideRow.deletable, isFalse, reason: '用户手设的 override 只读');

    expect((await svc.deleteEntry(auto)).failure, isNull);
    expect(removed, <String>['auto']);
    expect(store.hasCover('auto'), isFalse);
    expect(File('$autoCover.json').existsSync(), isFalse);
    // 横幅不是刮削层的文件（BUG-6012：只存成书的背景图 item_images），这里不列也不删。
    expect(store.hasCover('pinned'), isTrue);
  });

  test('书的刮削层：列出之后用户钉选了，删除原语重读记录后拒绝', () async {
    BookArtStore.resetForTesting();
    addTearDown(BookArtStore.resetForTesting);
    final Directory thumbs = Directory(p.join(docs.path, 'thumbnails'))
      ..createSync();
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final BookArtStore store = BookArtStore.of(thumbs, database: db);
    const BookArtRecord base = BookArtRecord(
      bookKey: 'b',
      source: 'bangumi',
      seriesId: '1',
      seriesTitle: 'S',
      scrapedAt: 1,
    );
    await store.write(record: base, coverBytes: _png(4, 6));
    final BookArtStorageOwner owner = BookArtStorageOwner(
      layers: store.layers,
      layerAt: store.layerAt,
      removeLayer: store.remove,
      titles: () async => const <String, String>{},
    );
    final StorageCategoryUsage covers = await coversOf(
      service(),
      fakeStorageActions(coverOwners: <CoverStorageOwner>[owner]),
    );
    final StorageEntryUsage entry = entryAt(covers, store.coverPathFor('b'));
    expect(entry.deletable, isTrue);

    await store.write(
      record: const BookArtRecord(
        bookKey: 'b',
        source: 'bangumi',
        seriesId: '1',
        seriesTitle: 'S',
        scrapedAt: 2,
        pinned: true,
      ),
    );
    expect(await owner.release(entry.id), t.storage_entry_cover_not_generated);
    expect(store.hasCover('b'), isTrue);
  });

  test('游戏封面来源 → 存储页判据', () {
    expect(storageCoverOriginOfGame(null), StorageCoverOrigin.unrecorded);
    for (final GalgameCoverOrigin origin in GalgameCoverOrigin.values) {
      expect(
        storageCoverOriginOfGame(origin),
        origin.isGenerated
            ? StorageCoverOrigin.generated
            : StorageCoverOrigin.userChosen,
        reason: origin.name,
      );
    }
    expect(
      <GalgameCoverOrigin>[
        for (final GalgameCoverOrigin o in GalgameCoverOrigin.values)
          if (o.isGenerated) o,
      ],
      <GalgameCoverOrigin>[
        GalgameCoverOrigin.scrapeAuto,
        GalgameCoverOrigin.directoryImage,
        GalgameCoverOrigin.exeIcon,
      ],
    );
    // 落库值冻结：改名会让存量行读成「来源没记录」。
    expect(
      <String>[
        for (final GalgameCoverOrigin o in GalgameCoverOrigin.values) o.wire,
      ],
      <String>[
        'user_file',
        'scrape_picked',
        'scrape_auto',
        'directory_image',
        'exe_icon',
      ],
    );
  });

  test('视频封面来源 → 存储页判据', () {
    expect(
      storageCoverOriginOfVideo(const CoverMeta(origin: CoverOrigin.autoFrame)),
      StorageCoverOrigin.generated,
    );
    for (final CoverOrigin origin in <CoverOrigin>[
      CoverOrigin.manual,
      CoverOrigin.sidecar,
      CoverOrigin.userScraped,
      CoverOrigin.cleanupReplacement,
    ]) {
      expect(
        storageCoverOriginOfVideo(CoverMeta(origin: origin)),
        StorageCoverOrigin.userChosen,
        reason: origin.name,
      );
    }
    for (final CoverOrigin origin in <CoverOrigin>[
      CoverOrigin.scraped,
      CoverOrigin.autoScraped,
      CoverOrigin.cleanupPending,
    ]) {
      expect(
        storageCoverOriginOfVideo(CoverMeta(origin: origin)),
        StorageCoverOrigin.unrecorded,
        reason: '${origin.name}：历史刮削由刮削资料清理按内容摘要回收，不在这里删',
      );
    }
    expect(storageCoverOriginOfVideo(null), StorageCoverOrigin.unrecorded);
  });
}
