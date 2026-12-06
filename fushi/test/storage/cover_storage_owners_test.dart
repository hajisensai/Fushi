import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart'
    show AutoFrameCoverReleaseResult;
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

import '../helpers/storage_test_owners.dart';

/// 封面类目按来源放开逐条删除（拍板台 design-arch-b1-cover-anime4k）：可删性只由来源
/// 推出——自动生成的可删、删除交给岛的原语（同一事务清引用）；用户定的、来源没记录的
/// 只读；没有岛认领的封面区域照旧按区域登记只读（BUG-5613）。
void main() {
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
    expect(gameRow.deletable, isFalse, reason: '游戏封面没有来源记录，整区只读');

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
