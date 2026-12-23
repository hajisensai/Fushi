// BUG-4245：原盘入库（DiscLibraryImporter）——扫描器与下载流水线共用的那一份。
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show ApplyInterceptor, Batch, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/disc/disc_library_import.dart';
import 'package:fushi_engine/media/video/disc/disc_library_rows.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../support/query_counter.dart';
import '../bluray/bluray_fixture.dart';

/// 在 [root] 下铺一张两条标题（各 1500 秒）的盘。
void _writeDisc(String root) {
  for (final String dir in <String>['PLAYLIST', 'CLIPINF', 'STREAM']) {
    Directory(p.join(root, 'BDMV', dir)).createSync(recursive: true);
  }
  const int start = 45000 * 4;
  const int seconds = 1500;
  for (final (int i, String clip) in <String>['00010', '00011'].indexed) {
    File(
      p.join(root, 'BDMV', 'PLAYLIST', '0000${i + 1}.mpls'),
    ).writeAsBytesSync(
      buildMplsFixture(
        playItems: <FixturePlayItem>[
          FixturePlayItem(
            clipId: clip,
            inTimeTicks: start,
            outTimeTicks: start + 45000 * seconds,
          ),
        ],
        marks: const <FixtureMark>[
          FixtureMark(playItemIndex: 0, timestampTicks: start),
        ],
      ),
    );
    File(p.join(root, 'BDMV', 'CLIPINF', '$clip.clpi')).writeAsBytesSync(
      buildClpiFixture(
        presentationStartTicks: start,
        presentationEndTicks: start + 45000 * seconds,
      ),
    );
    File(
      p.join(root, 'BDMV', 'STREAM', '$clip.m2ts'),
    ).writeAsBytesSync(Uint8List(4096));
  }
}

void main() {
  late FushiDatabase db;
  late Directory temp;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    temp = await Directory.systemTemp.createTemp('fushi-disc-import-');
  });

  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  test('一张盘一个 playlist 合集，成员是 .mpls，按标题顺序；重跑幂等', () async {
    final String root = p.join(temp.path, 'Show (2026)', 'DISC1');
    _writeDisc(root);
    final List<(int, String)> ready = <(int, String)>[];
    final DiscLibraryImporter importer = DiscLibraryImporter(db);

    final DiscLibraryImportReport first = await importer.importBlurayDiscs(
      <String>[root],
      sourceId: null,
      restoreDissolvedGroups: false,
      onCollectionReady: (int id, String disc) async => ready.add((id, disc)),
    );
    expect(first.imported, 1);
    final DiscLibraryImportedDisc disc = first.discs.single;
    expect(disc.name, 'DISC1');
    expect(disc.created, isTrue);
    expect(disc.titlePaths, <String>[
      p.join(root, 'BDMV', 'PLAYLIST', '00001.mpls'),
      p.join(root, 'BDMV', 'PLAYLIST', '00002.mpls'),
    ]);
    expect(ready, <(int, String)>[(disc.collectionId, root)]);

    final DiscLibraryImportReport again = await importer.importBlurayDiscs(
      <String>[root],
      sourceId: null,
      restoreDissolvedGroups: false,
    );
    expect(again.imported, 0, reason: '重跑对齐既有合集，不新建');
    expect(again.discs.single.collectionId, disc.collectionId);
    expect(again.discs.single.created, isFalse);
    expect(await db.getAllMediaCollections(), hasLength(1));
    expect(await db.allVideoBooks(), hasLength(2));
  });

  test('导入 / 重扫只读这张盘与它合集的行，不整表读视频库与合集', () async {
    final QueryCounter counter = QueryCounter();
    final FushiDatabase counted = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    try {
      await counted.batch((Batch b) {
        for (int i = 0; i < 300; i++) {
          b.insert(
            counted.videoBooks,
            VideoBooksCompanion.insert(
              bookUid: 'other$i',
              title: 'other$i',
              videoPath: rootRegistry.toStored(p.join(temp.path, 'o$i.mkv')),
            ),
          );
          b.insert(
            counted.mediaCollections,
            MediaCollectionsCompanion.insert(
              id: Value<int>(1000 + i),
              name: 'other$i',
              createdAt: 1,
              organizeKey: Value<String?>('title:video:other$i'),
            ),
          );
          b.insert(
            counted.mediaCollectionItems,
            MediaCollectionItemsCompanion.insert(
              collectionId: 1000 + i,
              mediaType: MediaKind.video.dbValue,
              entryKey: 'other$i',
            ),
          );
        }
      });
      final List<String> roots = <String>[
        for (int i = 1; i <= 3; i++) p.join(temp.path, 'Show $i', 'DISC1'),
      ]..forEach(_writeDisc);
      for (int round = 0; round < 2; round++) {
        counter.reset();
        await DiscLibraryImporter(counted).importBlurayDiscs(
          roots,
          sourceId: null,
          restoreDissolvedGroups: false,
        );
        expect(
          counter.selects.where(
            (String s) =>
                (s.contains('"video_book') ||
                    s.contains('FROM "media_collection')) &&
                !s.contains(' WHERE ') &&
                !s.contains(' LIMIT '),
          ),
          isEmpty,
        );
        expect(counter.rows, lessThan(300));
      }
      expect(await videoRowsOnDisc(counted, roots.first), hasLength(2));
    } finally {
      await counted.close();
    }
  });

  test('盘上的行：前缀相同的别的盘不算，刚写进库的当场看得见', () async {
    Future<void> add(String uid, String path) => db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(uid),
        title: Value<String>(uid),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
      ),
    );
    final String disc = p.join(temp.path, 'Disc 1');
    String member(String root) =>
        p.join(root, 'BDMV', 'PLAYLIST', '00001.mpls');
    await add('mine', member(disc));
    await add('sibling', member('${disc}0'));
    await add('nested', member(p.join(disc, 'Bonus')));
    await add('plain', p.join(disc, 'movie.mkv'));
    Future<List<String>> rows() async => <String>[
      for (final VideoBookRow row in await videoRowsOnDisc(db, disc))
        row.bookUid,
    ];
    expect(await rows(), <String>['mine']);
    await add('dvd', p.join(disc, 'VIDEO_TS', 'TITLE_01.dvdtitle'));
    expect(await rows(), unorderedEquals(<String>['mine', 'dvd']));
  });

  test('目录名里带反斜杠的 POSIX 盘根也按目录查得到', () async {
    // 库内形态与宿主平台无关，直接用库内路径写。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('odd'),
        title: const Value<String>('odd'),
        videoPath: Value<StoredPath?>(
          ExternalPath(r'/m/a\b/BDMV/PLAYLIST/00001.mpls'),
        ),
      ),
    );
    final List<VideoBookRow> rows = await db.videoBooksUnderStoredPaths(
      <StoredPath>[ExternalPath(r'/m/a\b')],
    );
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>['odd']);
  });

  test('不同作品的盘同号播放列表身份不同：删掉旧盘后新盘不继承旧盘的合集成员', () async {
    // 实例：辉夜姬 Disc 1 的 00001.mpls 拿到了删掉的上低音号盘留下的 `video/00001`，
    // 出现在上低音号的用户合集里。身份必须带盘名，不能只按 `00001` 派生。
    final String rootA = p.join(temp.path, 'Show A', 'Disc 1');
    final String rootB = p.join(temp.path, 'Show B', 'Disc 1');
    _writeDisc(rootA);
    _writeDisc(rootB);
    final DiscLibraryImporter importer = DiscLibraryImporter(db);

    await importer.importBlurayDiscs(
      <String>[rootA],
      sourceId: null,
      restoreDissolvedGroups: false,
    );
    final List<String> uidsA = <String>[
      for (final VideoBookRow row in await db.allVideoBooks()) row.bookUid,
    ]..sort();
    expect(uidsA, <String>[
      'video/Show A Disc 1 - 00001',
      'video/Show A Disc 1 - 00002',
    ]);
    final int userList = await db.createMediaCollection('Show A 观看顺序');
    for (final String uid in uidsA) {
      await db.addToCollection(userList, MediaKind.video, uid);
    }
    // 只删视频行、合集成员留着（配对设备副本 / 备份恢复的单删路径就是这样）。
    await db.deleteVideoBooks(uidsA, removeFromCollections: false);

    await importer.importBlurayDiscs(
      <String>[rootB],
      sourceId: null,
      restoreDissolvedGroups: false,
    );
    final List<String> uidsB = <String>[
      for (final VideoBookRow row in await db.allVideoBooks()) row.bookUid,
    ]..sort();
    expect(uidsB, <String>[
      'video/Show B Disc 1 - 00001',
      'video/Show B Disc 1 - 00002',
    ]);
    final Set<String> userMembers = <String>{
      for (final MediaCollectionItemRow item in await db.getCollectionItems(
        userList,
      ))
        item.entryKey,
    };
    expect(userMembers.intersection(uidsB.toSet()), isEmpty);
  });

  test('用户删过盘合集：扫描（不恢复）不复活，下载入库（恢复）重建', () async {
    final String root = p.join(temp.path, 'DISC1');
    _writeDisc(root);
    final DiscLibraryImporter importer = DiscLibraryImporter(db);
    final DiscLibraryImportReport first = await importer.importBlurayDiscs(
      <String>[root],
      sourceId: null,
      restoreDissolvedGroups: false,
    );
    await db.deleteMediaCollection(first.discs.single.collectionId);

    final DiscLibraryImportReport scanned = await importer.importBlurayDiscs(
      <String>[root],
      sourceId: null,
      restoreDissolvedGroups: false,
    );
    expect(scanned.discs, isEmpty);
    expect(await db.getAllMediaCollections(), isEmpty);

    final DiscLibraryImportReport downloaded = await importer.importBlurayDiscs(
      <String>[root],
      sourceId: null,
      restoreDissolvedGroups: true,
    );
    expect(downloaded.discs.single.created, isTrue);
    expect(await db.getAllMediaCollections(), hasLength(1));
  });

  test('读不出的盘（半张盘 / 不是 DVD 的镜像）记进 unreadable，不报错', () async {
    final String half = p.join(temp.path, 'HALF');
    Directory(p.join(half, 'BDMV', 'PLAYLIST')).createSync(recursive: true);
    final File iso = File(p.join(temp.path, 'data.iso'))
      ..writeAsBytesSync(Uint8List(4096));
    final DiscLibraryImporter importer = DiscLibraryImporter(db);

    final DiscLibraryImportReport bd = await importer.importBlurayDiscs(
      <String>[half],
      sourceId: null,
      restoreDissolvedGroups: true,
    );
    expect(bd.unreadable, <String>[half]);
    final DiscLibraryImportReport dvd = await importer.importDvdDiscs(
      <String>[iso.path],
      sourceId: null,
      restoreDissolvedGroups: true,
    );
    expect(dvd.discs, isEmpty);
    expect(dvd.failed, isEmpty);
    expect(dvd.unreadable, <String>[iso.path]);
    expect(await db.getAllMediaCollections(), isEmpty);
  });
}
